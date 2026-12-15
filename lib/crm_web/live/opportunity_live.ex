defmodule CrmWeb.OpportunityLive do
  @moduledoc """
  An opportunity's page: its details, changed in place; its stage, moved here; its owner; and
  its timeline, notes, tasks, emails and meetings (`CrmWeb.Live.RecordTabs`). From here it is
  deleted to the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records, RecordTabs}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(:opportunity_id, id) |> assign(:editing, false) |> load()

    case socket.assigns.opportunity do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "No such opportunity")
         |> push_navigate(to: ~p"/opportunities")}

      opportunity ->
        {:ok,
         socket
         |> assign(:page_title, Records.name(opportunity.name, "Opportunity"))
         |> CrmWeb.OpportunitiesLive.assign_choices()
         |> RecordTabs.mount(:opportunity, id)}
    end
  end

  defp load(socket) do
    id = socket.assigns.opportunity_id
    opportunity = ContractCall.row(socket, "crm.find_opportunity", %{opportunity_id: id})
    assign(socket, :opportunity, opportunity)
  end

  @impl true
  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, form: edit_form(socket.assigns.opportunity))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :editing, false)}

  def handle_event("save", %{"opportunity" => params}, socket) do
    input = %{
      opportunity_id: socket.assigns.opportunity_id,
      name: Records.blank(params["name"]),
      amount: Records.money(params["amount"], params["currency"]),
      close_date: Records.date(params["close_date"]),
      company_id: Records.blank(params["company_id"]),
      point_of_contact_id: Records.blank(params["point_of_contact_id"])
    }

    case ContractCall.command(socket, "crm.edit_opportunity", input) do
      {:ok, _receipt} ->
        {:noreply,
         socket |> put_flash(:info, "Opportunity changed") |> assign(:editing, false) |> load()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :opportunity))}
    end
  end

  def handle_event("move", %{"stage" => stage}, socket),
    do:
      command(
        socket,
        "crm.move_opportunity",
        %{
          opportunity_id: socket.assigns.opportunity_id,
          stage: Labels.parse(:opportunity_stage, stage)
        },
        "Stage changed"
      )

  def handle_event("owner", %{"to" => to}, socket) do
    owner = if to == "me", do: socket.assigns.actor.subject

    command(
      socket,
      "crm.assign_opportunity_owner",
      %{opportunity_id: socket.assigns.opportunity_id, owner_id: owner},
      "Owner changed"
    )
  end

  def handle_event("delete", _params, socket),
    do:
      command(
        socket,
        "crm.delete_opportunity",
        %{opportunity_id: socket.assigns.opportunity_id},
        "Opportunity deleted to the trash"
      )

  def handle_event("restore", _params, socket),
    do:
      command(
        socket,
        "crm.restore_opportunity",
        %{opportunity_id: socket.assigns.opportunity_id},
        "Opportunity restored"
      )

  def handle_event("destroy", _params, socket) do
    case ContractCall.command(socket, "crm.destroy_opportunity", %{
           opportunity_id: socket.assigns.opportunity_id
         }) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Opportunity deleted for good")
         |> push_navigate(to: ~p"/opportunities?trash=true")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _receipt} ->
        {:noreply, socket |> put_flash(:info, done) |> load() |> RecordTabs.load()}

      {:error, message} ->
        {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  defp edit_form(opportunity) do
    to_form(
      %{
        "name" => opportunity.name,
        "amount" => Records.amount(opportunity.amount),
        "currency" => Records.get(opportunity.amount, :currency_code) || "",
        "close_date" => Records.day(opportunity.close_date),
        "company_id" => opportunity.company_id || "",
        "point_of_contact_id" => opportunity.point_of_contact_id || ""
      },
      as: :opportunity
    )
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.opportunity.deleted_at != nil)

    ~H"""
    <Layouts.crm
      flash={@flash}
      palette={@palette}
      navigation={@navigation}
      favorites={@favorites}
      flush
    >
      <:title back={~p"/opportunities"} parent="Opportunities">
        {Records.name(@opportunity.name, "Unnamed opportunity")}
      </:title>
      <:actions>
        <.favorite_button kind="opportunity" id={@opportunity_id} favorites={@favorite_keys} />
        <.button
          :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_opportunity")}
          id="edit-opportunity"
          phx-click="edit"
        >
          <.icon name="hero-pencil-square" /> Edit
        </.button>
        <.button
          :if={!@deleted && ContractCall.can?(@actor, "crm.delete_opportunity")}
          id="delete-opportunity"
          phx-click="delete"
          data-confirm="Delete this opportunity to the trash?"
          class="btn btn-ghost"
        >
          <.icon name="hero-trash" /> Delete
        </.button>
        <.button
          :if={@deleted && ContractCall.can?(@actor, "crm.restore_opportunity")}
          id="restore-opportunity"
          phx-click="restore"
          variant="primary"
        >
          Restore
        </.button>
        <.button
          :if={@deleted && ContractCall.can?(@actor, "crm.destroy_opportunity")}
          id="destroy-opportunity"
          phx-click="destroy"
          data-confirm="Delete this for good? It cannot be restored."
          class="btn btn-error btn-soft"
        >
          Delete for good
        </.button>
      </:actions>

      <.record_page
        name={Records.name(@opportunity.name, "Unnamed opportunity")}
        meta={Records.added_and_changed(@opportunity)}
        deleted={@deleted}
      >
        <:aside>
          <.form :if={@editing} for={@form} id="opportunity-form" phx-submit="save" class="px-2">
            <.input field={@form[:name]} label="Name" />
            <.input field={@form[:close_date]} type="date" label="Close date" />
            <div class="flex gap-2">
              <div class="flex-1">
                <.input field={@form[:amount]} label="Amount" inputmode="decimal" />
              </div>
              <div class="w-24">
                <.input
                  field={@form[:currency]}
                  label="Currency for amount"
                  placeholder="EUR"
                  maxlength="3"
                />
              </div>
            </div>
            <.input
              field={@form[:company_id]}
              type="select"
              label="Company"
              options={@company_options}
            />
            <.input
              field={@form[:point_of_contact_id]}
              type="select"
              label="Point of contact"
              options={@person_options}
            />
            <div class="flex gap-2 pt-2">
              <.button id="opportunity-form-submit" variant="primary">Save</.button>
              <.button type="button" phx-click="cancel">Cancel</.button>
            </div>
          </.form>

          <.fields :if={!@editing}>
            <:field label="Stage" icon="hero-flag">
              <.chip id="opportunity-stage">{Labels.stage(@opportunity.stage)}</.chip>
              <.form
                :if={!@deleted && ContractCall.can?(@actor, "crm.move_opportunity")}
                for={%{}}
                id="move-opportunity"
                phx-change="move"
                class="mt-1.5 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
              >
                <.input
                  type="select"
                  name="stage"
                  value={Atom.to_string(@opportunity.stage)}
                  options={Labels.options(:opportunity_stage)}
                  aria-label="Move to a stage"
                  class="select select-sm w-full"
                />
              </.form>
            </:field>
            <:field label="Amount" icon="hero-banknotes">
              <span class="text-[12px] tabular-nums">{Records.money(@opportunity.amount)}</span>
            </:field>
            <:field label="Close date" icon="hero-calendar">
              <span class="text-[12px] tabular-nums">{Records.day(@opportunity.close_date)}</span>
            </:field>
            <:field label="Company" icon="hero-building-office-2">
              <.link
                :if={@opportunity.company_id}
                navigate={~p"/companies/#{@opportunity.company_id}"}
                id="opportunity-company"
                class="inline-flex items-center gap-1.5 hover:underline"
              >
                <.initial label={@companies[@opportunity.company_id] || "Unnamed company"} />
                {@companies[@opportunity.company_id] || "Unnamed company"}
              </.link>
            </:field>
            <:field label="Point of contact" icon="hero-user">
              <.link
                :if={@opportunity.point_of_contact_id}
                navigate={~p"/people/#{@opportunity.point_of_contact_id}"}
                id="opportunity-contact"
                class="inline-flex items-center gap-1.5 hover:underline"
              >
                <.initial
                  label={@people[@opportunity.point_of_contact_id] || "Unknown person"}
                  shape={:round}
                />
                {@people[@opportunity.point_of_contact_id] || "Unknown person"}
              </.link>
            </:field>
            <:field label="Owner" icon="hero-user-circle">
              <span id="opportunity-owner" class="eh-record text-fg-secondary">
                {@opportunity.owner_id || "Nobody"}
              </span>
              <span
                :if={!@deleted && ContractCall.can?(@actor, "crm.assign_opportunity_owner")}
                class="mt-1 flex flex-wrap gap-1"
              >
                <button
                  :if={@opportunity.owner_id != @actor.subject}
                  id="owner-me"
                  type="button"
                  phx-click="owner"
                  phx-value-to="me"
                  class="btn btn-ghost btn-xs"
                >
                  Make me the owner
                </button>
                <button
                  :if={@opportunity.owner_id}
                  id="owner-none"
                  type="button"
                  phx-click="owner"
                  phx-value-to="nobody"
                  class="btn btn-ghost btn-xs"
                >
                  Remove the owner
                </button>
              </span>
            </:field>
          </.fields>
          <.live_component
            :if={!@deleted}
            module={CrmWeb.ExplanationPanel}
            id="calculations"
            session={@session}
            subject={@actor.subject}
            record={{:opportunity, @opportunity_id}}
            scope={:detail}
            refresh={@value_key}
          />
          <CrmWeb.Live.ValuePanel.panel
            :if={!@deleted}
            state={@values}
            submission={@value_key}
            message={@value_message}
          />
        </:aside>

        <RecordTabs.tabs
          tab={@tab}
          result={@panel_result}
          denied={@denied_queries}
          actor={@panel_actor}
          note_form={@note_form}
          task_form={@task_form}
          uploads={@uploads}
          files_trash={@files_trash}
          files_title={@files_title}
        />
      </.record_page>
    </Layouts.crm>
    """
  end
end
