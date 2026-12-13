defmodule CrmWeb.SearchTraceTest do
  # Run alone in its own Mix invocation. The exporter is global to the VM.
  use CrmWeb.ApiCase

  require Record
  Record.defrecordp(:span, Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl"))

  test "Bandit redacts the search term on success and on rejected requests" do
    :ok = :otel_batch_processor.set_exporter(:otel_exporter_pid, self())

    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    auth = [{~c"authorization", String.to_charlist("Bearer " <> member("search-probe"))}]
    marker = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

    requests =
      for group <- ~w(companies people tasks opportunities),
          {suffix, headers, expected} <- [
            {"", auth, 200},
            {"", [], 401},
            {"/x", auth, 404},
            {"/x", [], 401},
            {"/x/y", auth, 404},
            {"/x/y", [], 401},
            {"?page=bad", auth, 422}
          ] do
        url = URI.parse("http://127.0.0.1:#{port}/api/queries/crm.search_#{group}#{suffix}")

        target =
          url |> URI.append_query("term=#{marker}") |> URI.to_string() |> String.to_charlist()

        {:ok, {{_, status, _}, _, _}} = :httpc.request(:get, {target, headers}, [], [])
        assert status == expected
        {url.path, status}
      end

    # A response can arrive just before Bandit finishes its span. Require the
    # matching server span for every request, even when no spans were exported.
    assert Enum.sort(collect(marker, [], length(requests), 20)) == Enum.sort(requests)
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
