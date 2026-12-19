defmodule CrmWeb.WorkspaceViewAccess do
  @moduledoc """
  Narrow input-dependent queries before normal router dispatch.
  Unscoped engine authorization receives neither the kind nor the view ID.
  """
  import Plug.Conn
  alias Crm.WorkspaceViews
  alias Crm.WorkspaceViews.Definition
  @qualifications Crm.Companies.Qualifications.writes()
  @booking_writes Crm.Bookings.writes()
  @explanations Crm.Explanations.Access.actions()
  @booking_reads Crm.Bookings.reads()
  @values Crm.CustomValues.actions()
  @behaviour Plug
  @impl true
  def init(opts), do: opts
  @impl true
  def call(%{method: "GET", path_info: [api, queries, action]} = conn, _) do
    case Enum.map([api, queries, action], &URI.decode/1) do
      ["api", "queries", name]
      when name in ~w(crm.list_opportunity_views crm.resolve_opportunity_view) ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> EhosContract.Auth.Plug.call([])
        |> opportunity_access(name)

      ["api", "queries", name] when name in @explanations ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> EhosContract.Auth.Plug.call([])
        |> explanation_access(name)

      ["api", "queries", "crm.list_company_qualifications"]
      when conn.private.ambiguous_workspace_params ->
        %{conn | query_params: Map.put(conn.query_params, "record_ids", "invalid")}

      ["api", "queries", name]
      when name in @booking_reads or name == "crm.company_directory_totals" ->
        conn |> EhosContract.Auth.Plug.call([]) |> booking_access(name)

      ["api", "queries", "crm.find_metric_formula" = name] ->
        conn |> EhosContract.Auth.Plug.call([]) |> formula_access(name)

      ["api", "queries", name] when name in @values ->
        conn |> EhosContract.Auth.Plug.call([]) |> value_access(name)

      ["api", "queries", name]
      when name in ~w(crm.list_workspace_views crm.find_workspace_view crm.list_metrics crm.find_metric crm.metric_dependencies crm.list_custom_fields crm.find_custom_field crm.custom_field_dependencies) ->
        conn |> EhosContract.Auth.Plug.call([]) |> authorize(name)

      _ ->
        conn
    end
  end

  def call(%{method: "POST", path_info: [api, commands, action]} = conn, _) do
    case Enum.map([api, commands, action], &URI.decode/1) do
      ["api", "commands", name]
      when name in ~w(crm.save_opportunity_view crm.revise_opportunity_view) ->
        conn |> EhosContract.Auth.Plug.call([]) |> opportunity_access(name)

      ["api", "commands", name] when name in @qualifications ->
        register_before_send(conn, &check_duplicate(&1, name))

      ["api", "commands", name] when name in @booking_writes ->
        conn |> EhosContract.Auth.Plug.call([]) |> booking_access(name)

      ["api", "commands", name]
      when name in ~w(crm.save_metric_formula crm.activate_metric_formula) ->
        conn |> EhosContract.Auth.Plug.call([]) |> formula_access(name)

      ["api", "commands", name] when name in @values ->
        conn |> EhosContract.Auth.Plug.call([]) |> value_access(name)

      ["api", "commands", name]
      when name in ~w(crm.set_reporting_currency crm.define_metric crm.revise_metric crm.activate_manual_metric crm.set_metric_enabled crm.restore_metric_version crm.define_custom_field crm.revise_custom_field crm.archive_custom_field) ->
        register_before_send(conn, &check_duplicate(&1, name))

      _ ->
        conn
    end
  end

  def call(conn, _), do: conn

  defp opportunity_access(%{halted: true} = conn, _), do: conn

  defp opportunity_access(conn, name) do
    actor = conn.assigns.ehos_contract_actor
    params = if conn.method == "GET", do: conn.query_params, else: conn.body_params

    cond do
      not Crm.OpportunityViews.allowed?(actor, name) ->
        conn

      not is_map(params) or conn.private[:ambiguous_workspace_params] == true ->
        respond(conn, 422, %{error: "invalid_parameters"})

      not Crm.OpportunityViews.access?(actor, name, params) ->
        deny(conn)

      conn.method == "POST" ->
        register_before_send(conn, &opportunity_receipt(&1, actor, name, params))

      name == "crm.list_opportunity_views" and not valid_page?(params) ->
        respond(conn, 422, %{error: "invalid_page"})

      name == "crm.list_opportunity_views" ->
        list_views(conn, actor)

      true ->
        conn
    end
  end

  # A :many query cannot signal an outage with its rows. Run the normal
  # authenticated route in the readiness snapshot, then stop endpoint dispatch.
  defp list_views(conn, actor) do
    Crm.ReadModels.consistent(fn ->
      if Crm.OpportunityViews.list_ready?(actor) do
        conn |> CrmWeb.Router.call(CrmWeb.Router.init([])) |> halt()
      else
        respond(conn, 503, %{error: "views_unavailable"})
      end
    end)
  end

  defp valid_page?(%{"page" => p, "page_size" => s}) when is_binary(p) and is_binary(s) do
    with {page, ""} when page > 0 <- Integer.parse(p),
         {size, ""} when size in 1..100 <- Integer.parse(s),
         do: true,
         else: (_ -> false)
  end

  defp valid_page?(_), do: true

  defp opportunity_receipt(%{status: 200} = conn, actor, name, p) do
    with {:ok, %{"duplicate" => true, "command_id" => id}} <- Jason.decode(conn.resp_body),
         false <- Crm.OpportunityViews.matches?(actor, id, name, p) do
      %{conn | status: 409, resp_body: Jason.encode!(%{error: "submission_unavailable"})}
    else
      _ -> conn
    end
  end

  defp opportunity_receipt(conn, _, _, _), do: conn

  defp explanation_access(%{halted: true} = conn, _), do: conn

  defp explanation_access(conn, name) do
    p = conn.query_params

    keys =
      case name do
        "crm.explain_company_abv" -> ~w(company_id surface view_id reference cursor)
        "crm.explain_company_metric" -> ~w(company_id metric_id surface view_id reference)
        _ -> ~w(opportunity_id metric_id surface reference)
      end

    cond do
      not Crm.Authorizer.direct?(conn.assigns.ehos_contract_actor, name) ->
        # EHOS records the action refusal before it decodes parameters.
        conn

      not Crm.Explanations.Access.allowed?(conn.assigns.ehos_contract_actor, name, %{
        reference: p["reference"],
        view_id: p["view_id"]
      }) ->
        deny(conn)

      conn.private[:ambiguous_workspace_params] or
          not Enum.all?(p, fn {k, v} -> k in keys and is_binary(v) and v != "" end) ->
        respond(conn, 422, %{error: "invalid_parameters"})

      true ->
        conn
    end
  end

  defp allowed_read_or_write?(actor, "crm.company_directory_totals"),
    do: Crm.Companies.Totals.allowed?(actor)

  defp allowed_read_or_write?(actor, name), do: Crm.Bookings.allowed?(actor, name)

  defp booking_access(%{halted: true} = conn, _), do: conn

  defp booking_access(conn, name) do
    cond do
      not allowed_read_or_write?(conn.assigns.ehos_contract_actor, name) ->
        # Let the engine authorize and audit the refusal before decoding.
        conn

      conn.private[:ambiguous_workspace_params] ->
        respond(conn, 422, %{error: "ambiguous_parameters"})

      name in ~w(crm.company_directory_totals crm.company_abv_totals) and
          not Enum.all?(conn.query_params, fn {key, v} ->
            key in ~w(q filter group_by in_trash) and is_binary(v)
          end) ->
        respond(conn, 422, %{error: "invalid_parameters"})

      conn.method == "POST" ->
        register_before_send(conn, &check_duplicate(&1, name))

      true ->
        conn
    end
  end

  defp formula_access(%{halted: true} = conn, _), do: conn

  defp formula_access(conn, name) do
    params = if conn.method == "GET", do: conn.query_params, else: conn.body_params

    cond do
      not Crm.Metrics.Review.access?(conn.assigns.ehos_contract_actor, name, params) ->
        deny(conn)

      conn.private[:ambiguous_workspace_params] ->
        respond(conn, 422, %{error: "ambiguous_parameters"})

      conn.method == "POST" ->
        register_before_send(conn, &check_duplicate(&1, name))

      true ->
        conn
    end
  end

  defp value_access(%{halted: true} = conn, _), do: conn

  defp value_access(conn, name) do
    {kind, op} = Crm.CustomValues.action(name)
    params = conn.query_params

    required =
      if op == :current,
        do: ~w(record_ids field_id),
        else: ["#{kind}_id", "field_id", "cursor", "limit"]

    cond do
      not Crm.CustomValues.allowed?(conn.assigns.ehos_contract_actor, kind, op) ->
        deny(conn)

      conn.method == "POST" ->
        register_before_send(conn, &check_duplicate(&1, name))

      conn.private[:ambiguous_workspace_params] ->
        respond(conn, 422, %{error: "ambiguous_parameters"})

      Enum.any?(required, &(not Map.has_key?(params, &1))) ->
        conn

      not Crm.CustomFields.Rules.id?(params["field_id"]) or
          not Crm.CustomValues.valid_input?(kind, op, params) ->
        respond(conn, 422, %{error: "invalid_parameters"})

      true ->
        conn
    end
  end

  defp verifier(name) when name in @qualifications, do: Crm.Companies.Qualifications
  defp verifier(name) when name in @booking_writes, do: Crm.Bookings
  defp verifier("crm.set_reporting_currency"), do: Crm.Reporting.Status
  defp verifier(name) when name in @values, do: Crm.CustomValues.Store

  defp verifier(name),
    do: if(String.ends_with?(name, "custom_field"), do: Crm.CustomFields, else: Crm.Metrics)

  # EHOS keys identify the original receipt even when the caller changes the body.
  defp check_duplicate(%{status: 200} = conn, name) do
    with {:ok, %{"duplicate" => true, "command_id" => id}} <- Jason.decode(conn.resp_body),
         module = verifier(name),
         false <- module.matches?(id, name, conn.body_params) do
      %{conn | status: 409, resp_body: Jason.encode!(%{error: "idempotency_key_reused"})}
    else
      _ -> conn
    end
  end

  defp check_duplicate(conn, _), do: conn

  defp authorize(%{halted: true} = conn, _), do: conn

  defp authorize(conn, name) do
    actor = conn.assigns.ehos_contract_actor
    params = conn.query_params

    cond do
      name in ~w(crm.list_metrics crm.find_metric crm.metric_dependencies) ->
        cond do
          not Crm.Metrics.permits?(actor, name) ->
            deny(conn)

          conn.private[:ambiguous_workspace_params] ->
            respond(conn, 422, %{error: "ambiguous_parameters"})

          Crm.Metrics.access?(actor, name, params) ->
            conn

          true ->
            deny(conn)
        end

      name in ~w(crm.list_custom_fields crm.find_custom_field crm.custom_field_dependencies) ->
        fields(conn, actor, name, params)

      not Crm.Authorizer.permits?(
        actor,
        Crm.Contracts.WorkspaceDirectoryViews,
        "workspace_view_id",
        [name]
      ) ->
        deny(conn)

      conn.private[:ambiguous_workspace_params] ->
        respond(conn, 422, %{error: "ambiguous_parameters"})

      permitted?(actor, name, params) ->
        conn

      true ->
        deny(conn)
    end
  end

  defp fields(conn, actor, "crm." <> action, params) do
    cond do
      not Crm.CustomFields.permits?(actor, action) ->
        deny(conn)

      conn.private[:ambiguous_workspace_params] ->
        respond(conn, 422, %{error: "ambiguous_parameters"})

      field_access?(actor, action, params) ->
        conn

      true ->
        deny(conn)
    end
  end

  defp field_access?(actor, "list_custom_fields", %{"record_kind" => kind})
       when kind in ~w(company person opportunity),
       do: Crm.CustomFields.reads?(actor, Crm.CustomFields.Rules.kind(kind))

  defp field_access?(actor, "find_custom_field", %{"field_id" => id}) do
    Enum.all?([:company, :person, :opportunity], &Crm.CustomFields.reads?(actor, &1)) or
      (Crm.CustomFields.Rules.id?(id) and
         Crm.CustomFields.reads?(
           actor,
           Crm.CustomFields.Rules.kind(Crm.CustomFields.record_kind(id))
         ))
  end

  defp field_access?(_, _, _), do: true

  defp permitted?(actor, "crm.list_workspace_views", %{"kind" => kind})
       when kind in ~w(company person),
       do: Definition.directory?(actor, if(kind == "company", do: :company, else: :person))

  defp permitted?(actor, "crm.find_workspace_view", %{"workspace_view_id" => id})
       when is_binary(id) and byte_size(id) in 1..255 do
    # Only a viewer with every directory can safely distinguish absence.
    (Definition.directory?(actor, :company) and Definition.directory?(actor, :person)) or
      String.contains?(id, <<0>>) or not is_nil(WorkspaceViews.find(actor, id))
  end

  defp permitted?(_, _, _), do: true

  defp deny(conn), do: respond(conn, 403, %{refused: "missing_capability"})

  defp respond(conn, status, body),
    do:
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, Jason.encode!(body))
      |> halt()
end
