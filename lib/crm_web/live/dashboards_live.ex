defmodule CrmWeb.DashboardsLive do
  @moduledoc """
  The dashboards, as a grid of cards, and the trash, from where one is restored or destroyed
  for good. A dashboard is created here, empty, and opened on its own page to be built.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Dashboards")}

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:trash, params["trash"] == "true")
     |> assign(:q, params["q"] || "")
     |> assign(:params, Map.take(params, ~w(q trash)))
     |> load()}
  end

  defp load(socket) do
    rows =
      socket
      |> ContractCall.rows("crm.list_dashboards", %{in_trash: socket.assigns.trash})
      |> Records.search(socket.assigns.q, &[&1.title])

    assign(socket, :dashboards, rows)
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    params =
      socket.assigns.params |> Map.put("q", q) |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    {:noreply, push_patch(socket, to: "/dashboards?" <> URI.encode_query(params))}
  end

  def handle_event("add", _params, socket) do
    case ContractCall.command(socket, "crm.create_dashboard", %{title: "Untitled dashboard"}) do
      {:ok, receipt} ->
        {:noreply,
         push_navigate(socket, to: ~p"/dashboards/#{receipt.identity.dashboard_id}?edit=true")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event(action, %{"id" => id}, socket) when action in ~w(restore destroy) do
    case ContractCall.command(socket, "crm.#{action}_dashboard", %{dashboard_id: id}) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} current={:dashboards} favorites={@favorites}>
      <:title icon="hero-chart-bar" count={length(@dashboards)}>
        {if(@trash, do: "Dashboards in the trash", else: "Dashboards")}
      </:title>
      <:actions>
        <.button
          :if={!@trash && ContractCall.can?(@actor, "crm.create_dashboard")}
          id="add-dashboard"
          phx-click="add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Create a dashboard
        </.button>
      </:actions>
      <:toolbar>
        <.toolbar
          id="dashboards-toolbar"
          q={@q}
          trash={@trash}
          path={~p"/dashboards"}
          params={@params}
        />
      </:toolbar>

      <.empty :if={@dashboards == []} id="dashboards-empty">
        {if(@trash, do: "The trash is empty.", else: "No dashboards yet.")}
      </.empty>

      <div id="dashboards" class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <article
          :for={dashboard <- @dashboards}
          id={"dashboard-#{dashboard.dashboard_id}"}
          class="flex flex-col gap-3 rounded-xl border border-line-faint bg-surface-3 p-4 transition-colors hover:border-line-strong"
        >
          <.link
            navigate={~p"/dashboards/#{dashboard.dashboard_id}"}
            class="flex items-center gap-2.5 text-[14px] font-medium"
          >
            <span class="grid size-7 shrink-0 place-items-center rounded-md border border-line-soft bg-surface-2">
              <.icon name="hero-chart-bar" class="size-4" />
            </span>
            {Records.name(dashboard.title, "Untitled dashboard")}
          </.link>
          <p class="font-mono text-[11px] font-medium tracking-[.05em] text-fg-tertiary">
            {length(Records.get(dashboard.layout, :widgets) || [])} WIDGETS · CHANGED {Records.day(
              dashboard.changed_at
            )}
          </p>
          <div :if={@trash} class="flex gap-2">
            <.button
              :if={ContractCall.can?(@actor, "crm.restore_dashboard")}
              id={"restore-#{dashboard.dashboard_id}"}
              phx-click="restore"
              phx-value-id={dashboard.dashboard_id}
              class="btn btn-sm"
            >
              Restore
            </.button>
            <.button
              :if={ContractCall.can?(@actor, "crm.destroy_dashboard")}
              id={"destroy-#{dashboard.dashboard_id}"}
              phx-click="destroy"
              phx-value-id={dashboard.dashboard_id}
              data-confirm="Delete this for good? It cannot be restored."
              class="btn btn-sm btn-error btn-soft"
            >
              Delete for good
            </.button>
          </div>
        </article>
      </div>
    </Layouts.crm>
    """
  end
end
