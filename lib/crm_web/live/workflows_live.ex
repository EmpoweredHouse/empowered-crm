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
    <Layouts.crm flash={@flash} current={:workflows} favorites={@favorites}>
      <:title icon="hero-bolt" count={length(@workflows)}>Workflows</:title>
      <.form
        :if={ContractCall.can?(@actor, "crm.create_workflow")}
        for={%{}}
        id="workflow-form"
        phx-submit="add"
        class="flex items-end gap-2"
      >
        <.input type="text" name="workflow[name]" value="" label="New workflow" />
        <.button id="workflow-add" variant="primary">Create</.button>
      </.form>
      <.empty :if={@workflows == []} id="workflows-empty">No workflows yet.</.empty>
      <.table id="workflows" rows={@workflows} row_id={&"workflow-#{&1.workflow_id}"}>
        <:col :let={w} label="Workflow">
          <.link navigate={~p"/workflows/#{w.workflow_id}"}>{w.name}</.link>
        </:col>
        <:col :let={w} label="Active">{if(w.active_version_id, do: "Yes", else: "No")}</:col>
        <:col :let={w} label="Versions">{length(w.version_ids)}</:col>
      </.table>
    </Layouts.crm>
    """
  end
end
