defmodule CrmWeb.ReportingPanel do
  @moduledoc "Organization settings for reporting and public rate availability."
  use CrmWeb, :live_component
  alias CrmWeb.ContractCall

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :status),
      do: {:ok, socket},
      else: {:ok, load(assign(socket, codes: Crm.Reporting.Setting.codes()))}
  end

  defp load(socket) do
    with {:ok, actor} <- ContractCall.actor(socket),
         {:ok, status} <- ContractCall.query(actor, "crm.find_reporting_currency") do
      assign(socket,
        status: status,
        write: Crm.Authorizer.direct?(actor, "crm.set_reporting_currency"),
        key: Ecto.UUID.generate()
      )
    else
      _ -> assign(socket, status: nil, write: false)
    end
  end

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, load(assign(socket, :message, nil))}

  def handle_event("save", params, socket) do
    with %{write: true, status: %{revision: rev}, key: key} <- socket.assigns,
         %{"currency" => code, "revision" => revision} when is_binary(code) <- params,
         true <- revision == Integer.to_string(rev),
         {:ok, actor} <- ContractCall.actor(socket),
         {:ok, _} <- ContractCall.query(actor, "crm.find_reporting_currency"),
         {:ok, _} <-
           ContractCall.command(
             actor,
             "crm.set_reporting_currency",
             %{reporting_id: "organization", expected_revision: rev, currency_code: code},
             key
           ) do
      {:noreply, socket |> assign(:message, "Reporting currency saved.") |> load()}
    else
      _ ->
        {:noreply,
         socket
         |> assign(
           :message,
           "Could not save. Check your access and the latest revision, then choose again."
         )
         |> load()}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="w-full max-w-2xl">
      <h1 class="text-[22px] font-medium">Reporting currency</h1>
      <p
        :if={assigns[:message]}
        role="status"
        class="mt-4 rounded-lg border border-line-soft bg-surface-3 p-3"
      >
        {assigns[:message]}
      </p>
      <p :if={!@status} role="alert" class="mt-4">You need permission to view reporting settings.</p>
      <div :if={@status} class="mt-5 space-y-5">
        <p>Pipeline totals use this currency. Original amounts stay in the currency entered.</p>
        <div class="rounded-lg border border-line-soft bg-surface-3 p-4">
          <h2 class="text-sm text-fg-secondary">Organization currency</h2>
          <strong class="text-xl">{@status.currency_code || "Not set"}</strong>
          <span class="ml-3 text-sm">Revision {@status.revision}</span>
          <p class="mt-4">ECB publication · {@status.publication_date || "No table available"}</p>
          <p :if={@status.refresh_failed} role="status">
            Refresh failed. Check again after the next scheduled refresh.
          </p>
          <p :if={@status.delayed && @status.publication_date} role="status">
            Publication delayed. Conversions still use the dated table above.
          </p>
        </div>
        <form
          :if={@write}
          id="reporting-form"
          phx-submit="save"
          phx-target={@myself}
          class="flex flex-wrap items-end gap-3"
        >
          <input type="hidden" name="revision" value={@status.revision} />
          <label class="flex flex-col gap-2">
            New currency
            <select name="currency" class="select" required>
              <option value="">Choose currency</option>
              <option :for={code <- @codes} value={code}>{code}</option>
            </select>
          </label>
          <.button variant="primary">Save currency</.button>
        </form>
        <p :if={!@write}>Only reporting administrators can change this setting.</p>
      </div>
      <.button class="btn btn-secondary mt-5" phx-target={@myself} phx-click="refresh">Refresh status</.button>
    </section>
    """
  end
end
