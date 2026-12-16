defmodule CrmWeb.SearchTraceTest do
  # Run alone in its own Mix invocation. The exporter is global to the VM.
  use CrmWeb.ApiCase

  require Record
  Record.defrecordp(:span, Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl"))

  test "Bandit redacts the search term on success and on rejected requests" do
    :ok = :otel_batch_processor.set_exporter(:otel_exporter_pid, self())

    http = CrmWeb.Endpoint.config(:http)

    pid =
      start_supervised!(
        {Bandit,
         plug: CrmWeb.Endpoint,
         http_1_options: Keyword.get(http, :http_1_options, []),
         port: 0,
         ip: :loopback,
         startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    auth = "Authorization: Bearer " <> member("search-probe") <> "\r\n"
    marker = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    previous = Logger.get_module_level(Phoenix.Logger)

    on_exit(fn ->
      Logger.delete_module_level(Phoenix.Logger)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(Phoenix.Logger, :debug)

    {requests, log} =
      ExUnit.CaptureLog.with_log([level: :debug], fn ->
        paths =
          Enum.flat_map(
            ~w(companies people tasks opportunities),
            &cases(&1, auth, "term=" <> marker)
          )

        pages =
          for {kind, field} <- [{"people", "job_title"}, {"companies", "name"}],
              {headers, status, suffix} <- [
                {auth, 200, ""},
                {"", 401, ""},
                {auth, 422, "&page=bad"}
              ] do
            filter = Jason.encode!(%{field: field, op: "eq", value: marker})
            padded = filter <> String.duplicate("\t", 4096 - byte_size(filter))
            q = marker <> String.duplicate("%", 128 - byte_size(marker))
            params = URI.encode_query(%{q: q, filter: padded})
            {"/api/queries/crm.page_#{kind}", headers, status, params <> suffix}
          end

        contacts =
          for {headers, status, kind} <- [
                {auth, 200, "company"},
                {"", 401, "person"},
                {auth, 422, "bad"}
              ] do
            {"/api/queries/crm.last_contacts", headers, status,
             "kind=#{kind}&record_ids=#{marker}&record_ids=other"}
          end

        workspace = [
          {"/api/queries/crm.find_workspace_view", auth, 200, "workspace_view_id=" <> marker},
          {"/api/queries/crm.find_workspace_view", "", 401, "workspace_view_id=" <> marker},
          {"/api/queries/crm.list_workspace_views", auth, 422, "kind=" <> marker}
        ]

        company = create(member("search-probe"), "crm.add_company", %{}, "company_id")

        account =
          for {action, value} <- [{"brief", %{brief: marker}}, {"tags", %{tags: [marker]}}],
              {headers, expected} <- [{auth, 200}, {auth, 422}, {"", 401}] do
            path = "/api/commands/crm.set_account_" <> action
            body = Jason.encode!(Map.merge(%{company_id: company, expected_revision: 0}, value))
            status = request(port, path <> "?brief=" <> marker, headers, body)
            assert status == expected
            {path, status}
          end

        unrelated = {"/api/queries/crm.list_tasks", auth, 200, "status=todo&status=done"}

        queries =
          for {path, headers, expected, target} <- [
                unrelated
                | [
                    {"/api/queries/crm.find_account_context", auth, 200,
                     "company_id=" <> company},
                    {"/api/queries/crm.find_account_context", "", 401, "company_id=" <> marker}
                  ] ++ workspace ++ contacts ++ pages ++ paths
              ] do
            status = request(port, path <> "?" <> target, headers)

            assert status == expected,
                   "Unexpected HTTP #{status} on #{path}, expected #{expected}"

            {path, status}
          end

        queries ++ account
      end)

    logged = String.contains?(log, marker)
    captured = String.contains?(log, "GET /api/queries/crm.search_tasks")
    assert captured
    refute logged

    # A response can arrive just before Bandit finishes its span. Require the
    # matching server span for every request, even when no spans were exported.
    assert Enum.sort(collect(marker, [], length(requests), 20)) == Enum.sort(requests)
  end

  defp cases(group, auth, query) do
    path = "/api/queries/crm.search_#{group}"

    rejected =
      for suffix <- ["/x", "/x/y", ";x", "%2Fx", "%ZZ"], headers <- [auth, ""] do
        {path <> suffix, headers, if(headers == "", do: 401, else: 404), query}
      end

    [
      {path, auth, 200, query},
      {path, "", 401, query},
      {path, auth, 422, query <> "&page=bad"},
      {"/API/queries/crm.search_#{group}/x", auth, 404, query},
      {"/API/queries/crm.search_#{group}/x", "", 404, query}
      | rejected
    ]
  end

  # Send the request target verbatim, including malformed percent escapes.
  defp request(port, target, headers), do: request(port, target, headers, nil)

  defp request(port, target, headers, body) do
    {:ok, socket} =
      :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false, packet: :line], 5000)

    try do
      :ok =
        :gen_tcp.send(socket, [
          if(body, do: "POST ", else: "GET "),
          target,
          " HTTP/1.1\r\nHost: localhost\r\n",
          headers,
          if(body,
            do: "Content-Type: application/json\r\nContent-Length: #{byte_size(body)}\r\n",
            else: ""
          ),
          "Connection: close\r\n\r\n",
          body || ""
        ])

      {:ok, "HTTP/1.1 " <> <<status::binary-size(3), _::binary>>} = :gen_tcp.recv(socket, 0, 5000)
      String.to_integer(status)
    after
      :gen_tcp.close(socket)
    end
  end

  defp collect(_marker, seen, _, 0), do: seen
  defp collect(_marker, seen, 0, _), do: seen

  defp collect(marker, seen, remaining, attempts) do
    :ok = :otel_tracer_provider.force_flush()
    drain(marker, seen, remaining, attempts)
  end

  defp drain(marker, seen, remaining, attempts) do
    receive do
      {:span, exported} ->
        # Never include the contents of a span in a failure report.
        leaked = String.contains?(:erlang.term_to_binary(exported), marker)
        refute leaked

        if span(exported, :kind) == :server do
          attrs = :otel_attributes.map(span(exported, :attributes))
          filtered = attrs[:"url.query"] == "[FILTERED]"
          assert filtered
          request = {attrs[:"url.path"], attrs[:"http.response.status_code"]}
          drain(marker, [request | seen], remaining - 1, attempts)
        else
          drain(marker, seen, remaining, attempts)
        end
    after
      50 -> collect(marker, seen, remaining, attempts - 1)
    end
  end
end
