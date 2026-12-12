defmodule CrmWeb.Live.RecordPanel do
  @moduledoc "The active record read and its recovery controls, shared by tabs and standalone files."

  use Phoenix.Component
  alias CrmWeb.ContractCall

  @spec load(Phoenix.LiveView.Socket.t(), String.t(), map()) :: Phoenix.LiveView.Socket.t()
  def load(socket, query, params), do: load(socket, query, params, ContractCall.actor(socket))

  @doc "Use the session refreshed for this event before entering a write transaction."
  @spec load(
          Phoenix.LiveView.Socket.t(),
          String.t(),
          map(),
          {:ok, EhosContract.Actor.t()} | {:error, term()}
        ) :: Phoenix.LiveView.Socket.t()
  def load(socket, query, params, session) do
    {actor, result} = read(session, query, params)

    {socket, result} = unpack(socket, result)

    assign(socket,
      panel_actor: actor || Map.get(socket.assigns, :panel_actor, socket.assigns.actor),
      panel_result: result
    )
  end

  defp unpack(socket, {:ok, %{files: rows, title: title}}),
    do: {assign(socket, :files_title, title), {:ok, rows}}

  defp unpack(socket, result), do: {socket, result}

  defp read(session, name, params) do
    case session do
      {:ok, actor} ->
        answer = CrmWeb.RecordQuery.current().read(actor, name, params)
        {actor, panel_result(answer)}

      {:error, _} = error ->
        {nil, panel_result(error)}
    end
  end

  defp panel_result({:ok, %{files: rows}} = result) when is_list(rows), do: result
  defp panel_result({:ok, rows}) when is_list(rows), do: {:ok, rows}
  defp panel_result({:error, reason}) when reason in [:signed_out, :expired], do: :signed_out

  defp panel_result({:error, reason})
       when reason in [:missing_capability, :unscoped_grant, :outside_scope, :not_found],
       do: :denied

  defp panel_result(_failure), do: :unavailable

  attr :result, :any, required: true
  slot :inner_block, required: true

  def content(assigns) do
    ~H"""
    <%= case @result do %>
      <% {:ok, rows} -> %>
        {render_slot(@inner_block, rows)}
      <% :signed_out -> %>
        <p role="alert">
          Your sign-in has ended.
          <.link href="/auth/ehos/sign-in" class="text-accent-ink underline">Sign in again</.link>
        </p>
      <% :unavailable -> %>
        <div class="flex flex-wrap items-center gap-3">
          <p role="alert">This section couldn’t load.</p>
          <button type="button" id="retry-panel" phx-click="retry_panel" class="btn btn-sm">
            Try again
          </button>
        </div>
      <% :denied -> %>
    <% end %>
    """
  end
end
