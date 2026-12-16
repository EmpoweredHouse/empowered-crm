defmodule CrmWeb.WorkflowsLive do
  @moduledoc "The workflows: each with its active version, if any. A workflow is created here."

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> assign(:page_title, "Workflows")
       |> assign(:workflows, ContractCall.rows(socket, "crm.list_workflows"))}

  @impl true
  def handle_event("add", %{"workflow" => %{"name" => name}}, socket) do
    case ContractCall.command(socket, "crm.create_workflow", %{
           name: Records.blank(name) || "Untitled workflow"
         }) do
      {:ok, r} -> {:noreply, push_navigate(socket, to: ~p"/workflows/#{r.identity.workflow_id}")}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-bolt" count={length(@workflows)}>Workflows</:title>
      <:actions>
        <.form
          :if={@navigation.can_create?}
          for={%{}}
          id="workflow-form"
          phx-submit="add"
          class="flex items-center gap-2 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
        >
          <.input
            type="text"
            name="workflow[name]"
            value=""
            placeholder="New workflow's name"
            aria-label="New workflow's name"
            class="input input-sm h-9 w-56"
          />
          <.button id="workflow-add" variant="primary">
            <.icon name="hero-plus" /> Create
          </.button>
        </.form>
      </:actions>
      <.empty :if={@workflows == []} id="workflows-empty">No workflows yet.</.empty>
      <.table
        :if={@workflows != []}
        id="workflows"
        container_class="-mx-4 first:-mt-4 border-b border-line-faint md:-mx-6 md:first:-mt-6 [&_td]:h-[52px] [&_td]:border-r-0 [&_th]:border-r-0"
        rows={@workflows}
        row_id={&"workflow-#{&1.workflow_id}"}
      >
        <:col :let={w} label="Workflow">
          <.link
            navigate={~p"/workflows/#{w.workflow_id}"}
            class="inline-flex items-center gap-2 font-medium hover:underline"
          >
            <span class="grid size-5 place-items-center rounded border border-line-soft">
              <.icon name="hero-bolt" class="size-3" />
            </span>
            {w.name}
          </.link>
        </:col>
        <:col :let={w} label="Status">
          <span class="inline-flex items-center gap-1.5">
            <.status_dot tone={if(w.active_version_id, do: :live, else: :idle)} />
            {if(w.active_version_id, do: "Active", else: "Inactive")}
          </span>
        </:col>
        <:col :let={w} label="Versions" num>{length(w.version_ids)}</:col>
        <:col :let={w} label="Added" num>{Records.day(w.added_at)}</:col>
      </.table>
    </Layouts.crm>
    """
  end
end
