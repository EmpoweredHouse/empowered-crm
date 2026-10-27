defmodule CrmWeb.DashboardLive do
  @moduledoc """
  A dashboard: its widgets, each its list read as whoever looks at it (`CrmWeb.Live.Widgets`).
  In edit mode a member adds widgets, removes them, moves them up and down and renames the
  dashboard; saving is one `crm.edit_dashboard` with the whole layout, which the contract holds
  to the CRM's lists. From here it is deleted to the trash, restored, and destroyed for good.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records, Widgets}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    socket = socket |> assign(:dashboard_id, id) |> load()

    case socket.assigns.dashboard do
      nil ->
        {:ok,
         socket |> put_flash(:error, "No such dashboard") |> push_navigate(to: ~p"/dashboards")}

      dashboard ->
        {:ok,
         socket
         |> assign(:page_title, Records.name(dashboard.title, "Dashboard"))
         |> assign(:choices, Widgets.choices())
         |> assign(:editing, false)
         |> then(&if(params["edit"] == "true", do: start_editing(&1), else: &1))}
    end
  end

  defp load(socket) do
    dashboard =
      ContractCall.row(socket, "crm.find_dashboard", %{dashboard_id: socket.assigns.dashboard_id})

    widgets = if dashboard, do: Enum.map(widgets(dashboard), &plain/1), else: []

    socket
    |> assign(:dashboard, dashboard)
    |> assign(:widgets, widgets)
    |> show_widgets()
  end

  defp widgets(dashboard), do: Records.get(dashboard.layout, :widgets) || []

  defp plain(widget),
    do:
      widget
      |> Records.to_map()
      |> Map.take([:title, :kind, :query, :parameters, :group_by, :width])

  defp show_widgets(socket),
    do: assign(socket, :shown, Enum.map(socket.assigns.widgets, &Widgets.show(socket, &1)))

  defp start_editing(socket) do
    socket
    |> assign(:editing, true)
    |> assign(:title_form, to_form(%{"title" => socket.assigns.dashboard.title}, as: :dashboard))
    |> assign(:widget_form, widget_form(%{}))
  end

  defp widget_form(params) do
    query = params["query"] || hd(Crm.Dashboards.Lists.names())

    to_form(
      %{
        "title" => params["title"] || "",
        "kind" => params["kind"] || "bar",
        "query" => query,
        "group_by" => params["group_by"] || "",
        "parameters" => params["parameters"] || "",
        "width" => params["width"] || "2"
      },
      as: :widget
    )
  end

  @impl true
  def handle_event("edit", _params, socket), do: {:noreply, start_editing(socket)}

  def handle_event("cancel", _params, socket),
    do: {:noreply, socket |> assign(:editing, false) |> load()}

  def handle_event("widget_change", %{"widget" => params}, socket),
    do: {:noreply, assign(socket, :widget_form, widget_form(params))}

  def handle_event("add_widget", %{"widget" => params}, socket) do
    widget = %{
      title: Records.blank(params["title"]) || "Untitled widget",
      kind: Labels.parse(:widget_kind, params["kind"]) || :bar,
      query: params["query"],
      parameters: Records.blank(params["parameters"]),
      group_by: Records.blank(params["group_by"]),
      width: width(params["width"])
    }

    {:noreply,
     socket
     |> assign(:widgets, socket.assigns.widgets ++ [widget])
     |> assign(:widget_form, widget_form(%{"query" => params["query"]}))
     |> show_widgets()}
  end

  def handle_event("remove_widget", %{"index" => index}, socket) do
    {:noreply,
     socket
     |> assign(:widgets, List.delete_at(socket.assigns.widgets, String.to_integer(index)))
     |> show_widgets()}
  end

  def handle_event("move_widget", %{"index" => index, "by" => by}, socket) do
    index = String.to_integer(index)
    to = index + String.to_integer(by)
    widgets = socket.assigns.widgets

    widgets =
      if to in 0..(length(widgets) - 1)//1 do
        {widget, rest} = List.pop_at(widgets, index)
        List.insert_at(rest, to, widget)
      else
        widgets
      end

    {:noreply, socket |> assign(:widgets, widgets) |> show_widgets()}
  end

  def handle_event("save", %{"dashboard" => %{"title" => title}}, socket) do
    input = %{
      dashboard_id: socket.assigns.dashboard_id,
      title: Records.blank(title),
      layout: %{widgets: socket.assigns.widgets}
    }

    case ContractCall.command(socket, "crm.edit_dashboard", input) do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, "Dashboard saved") |> assign(:editing, false) |> load()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event(action, _params, socket) when action in ~w(delete restore destroy) do
    case ContractCall.command(socket, "crm.#{action}_dashboard", %{
           dashboard_id: socket.assigns.dashboard_id
         }) do
      {:ok, _} when action == "destroy" ->
        {:noreply, push_navigate(socket, to: ~p"/dashboards?trash=true")}

      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp width(text) do
    case Integer.parse(text || "") do
      {n, ""} when n in 1..4 -> n
      _other -> 2
    end
  end

  defp span(%{width: 1}), do: "lg:col-span-1"
  defp span(%{width: 3}), do: "lg:col-span-3"
  defp span(%{width: 4}), do: "lg:col-span-4"
  defp span(_widget), do: "lg:col-span-2"

  defp list_label("crm.list_" <> object), do: String.capitalize(object)
  defp list_label(other), do: other

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:deleted, assigns.dashboard.deleted_at != nil)
      |> assign(:groupable, groupable(assigns))

    ~H"""
    <Layouts.crm flash={@flash} current={:dashboards} favorites={@favorites}>
      <.record_title
        eyebrow="Dashboard"
        title={Records.name(@dashboard.title, "Untitled dashboard")}
        deleted={@deleted}
      >
        <:actions>
          <.favorite_button kind="dashboard" id={@dashboard_id} favorites={@favorite_keys} />
          <.button
            :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_dashboard")}
            id="edit-dashboard"
            phx-click="edit"
          >
            Edit
          </.button>
          <.button
            :if={!@deleted && ContractCall.can?(@actor, "crm.delete_dashboard")}
            id="delete-dashboard"
            phx-click="delete"
            data-confirm="Delete this dashboard to the trash?"
          >
            Delete
          </.button>
          <.button
            :if={@deleted && ContractCall.can?(@actor, "crm.restore_dashboard")}
            id="restore-dashboard"
            phx-click="restore"
            variant="primary"
          >
            Restore
          </.button>
          <.button
            :if={@deleted && ContractCall.can?(@actor, "crm.destroy_dashboard")}
            id="destroy-dashboard"
            phx-click="destroy"
            data-confirm="Delete this for good? It cannot be restored."
            class="btn btn-error btn-soft"
          >
            Delete for good
          </.button>
        </:actions>
      </.record_title>

      <section
        :if={@editing}
        id="dashboard-editor"
        class="space-y-4 rounded border border-line-faint bg-surface-1 p-4"
      >
        <.form for={@title_form} id="dashboard-form" phx-submit="save" class="flex items-end gap-2">
          <.input field={@title_form[:title]} label="Title" />
          <.button id="dashboard-save" variant="primary">Save</.button>
          <.button type="button" phx-click="cancel">Cancel</.button>
        </.form>

        <.form
          for={@widget_form}
          id="widget-form"
          phx-change="widget_change"
          phx-submit="add_widget"
          class="grid gap-2 sm:grid-cols-3"
        >
          <.input field={@widget_form[:title]} label="Widget" />
          <.input
            field={@widget_form[:kind]}
            type="select"
            label="Shown as"
            options={Labels.options(:widget_kind)}
          />
          <.input
            field={@widget_form[:query]}
            type="select"
            label="List"
            options={for {name, _} <- @choices, do: {list_label(name), name}}
          />
          <.input
            field={@widget_form[:group_by]}
            type="select"
            label="Grouped by"
            options={[{"Nothing", ""} | Enum.map(@groupable, &{&1, &1})]}
          />
          <.input
            field={@widget_form[:parameters]}
            label="Filter, as JSON"
            placeholder={~s({"stage": "customer"})}
          />
          <.input
            field={@widget_form[:width]}
            type="select"
            label="Width"
            options={["1", "2", "3", "4"]}
          />
          <div class="sm:col-span-3">
            <.button id="widget-add">Add the widget</.button>
          </div>
        </.form>
      </section>

      <.empty :if={@widgets == []} id="widgets-empty">This dashboard has no widget yet.</.empty>

      <div id="widgets" class="grid gap-4 lg:grid-cols-4">
        <article
          :for={{{widget, shown}, index} <- Enum.with_index(Enum.zip(@widgets, @shown))}
          id={"widget-#{index}"}
          class={["space-y-3 rounded border border-line-faint bg-surface-1 p-4", span(widget)]}
        >
          <header class="flex items-start justify-between gap-2">
            <div>
              <h2 class="eh-h3">{widget.title}</h2>
              <p class="eh-caption text-fg-tertiary">{list_label(widget.query)}</p>
            </div>
            <div :if={@editing} class="flex gap-1">
              <button
                type="button"
                phx-click="move_widget"
                phx-value-index={index}
                phx-value-by="-1"
                class="btn btn-ghost btn-xs"
                aria-label="Move up"
              >
                <.icon name="hero-arrow-up-micro" class="size-3" />
              </button>
              <button
                type="button"
                phx-click="move_widget"
                phx-value-index={index}
                phx-value-by="1"
                class="btn btn-ghost btn-xs"
                aria-label="Move down"
              >
                <.icon name="hero-arrow-down-micro" class="size-3" />
              </button>
              <button
                id={"remove-widget-#{index}"}
                type="button"
                phx-click="remove_widget"
                phx-value-index={index}
                class="btn btn-ghost btn-xs"
                aria-label="Remove"
              >
                <.icon name="hero-x-mark-micro" class="size-3" />
              </button>
            </div>
          </header>

          <p :if={!shown.ok} id={"widget-#{index}-refused"} class="eh-body text-fg-tertiary">
            {shown.message}
          </p>
          <%= if shown.ok do %>
            <p :if={widget.kind == :number} id={"widget-#{index}-total"} class="eh-display">
              {shown.total}
            </p>
            <ul :if={widget.kind == :bar} id={"widget-#{index}-bars"} class="space-y-1">
              <li :for={{label, count} <- shown.groups} class="space-y-0.5">
                <div class="flex justify-between eh-caption">
                  <span>{label}</span><span>{count}</span>
                </div>
                <div class="h-2 rounded bg-surface-2">
                  <div class="h-2 rounded bg-accent" style={"width: #{percent(count, shown.total)}%"}>
                  </div>
                </div>
              </li>
            </ul>
            <table :if={widget.kind == :table} id={"widget-#{index}-table"} class="table table-sm">
              <tbody>
                <tr :for={{label, count} <- shown.groups}>
                  <td>{label}</td>
                  <td class="text-right">{count}</td>
                </tr>
                <tr :for={name <- if(shown.groups == [], do: shown.rows, else: [])}>
                  <td colspan="2">{name}</td>
                </tr>
              </tbody>
            </table>
          <% end %>
        </article>
      </div>
    </Layouts.crm>
    """
  end

  defp groupable(%{editing: true, widget_form: form, choices: choices}),
    do: choices |> List.keyfind(form[:query].value, 0, {nil, []}) |> elem(1)

  defp groupable(_assigns), do: []

  defp percent(_count, 0), do: 0
  defp percent(count, total), do: round(count * 100 / total)
end
