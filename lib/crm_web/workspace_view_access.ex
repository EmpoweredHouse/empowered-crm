defmodule CrmWeb.WorkspaceViewAccess do
  @moduledoc """
  Narrow the two input-dependent queries before normal router dispatch.
  Unscoped engine authorization receives neither the kind nor the view ID.
  """
  import Plug.Conn
  alias Crm.WorkspaceViews
  alias Crm.WorkspaceViews.Definition
  @behaviour Plug
  @impl true
  def init(opts), do: opts
  @impl true
  def call(%{method: "GET", path_info: [api, queries, action]} = conn, _) do
    case Enum.map([api, queries, action], &URI.decode/1) do
      ["api", "queries", name]
      when name in ~w(crm.list_workspace_views crm.find_workspace_view) ->
        conn |> EhosContract.Auth.Plug.call([]) |> authorize(name)

      _ ->
        conn
    end
  end

  def call(conn, _), do: conn

  defp authorize(%{halted: true} = conn, _), do: conn

  defp authorize(conn, name) do
    actor = conn.assigns.ehos_contract_actor
    params = conn.query_params

    cond do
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
