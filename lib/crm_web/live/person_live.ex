defmodule CrmWeb.PersonLive do
  @moduledoc """
  A person's page: their details, changed in place; the company they work at, which they are
  moved to and out of; the opportunities they are the point of contact of; and their timeline,
  notes, tasks, emails and meetings (`CrmWeb.Live.RecordTabs`). From here they are deleted to
  the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Records, RecordTabs}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(:person_id, id) |> assign(:editing, false) |> load()

    case socket.assigns.person do
      nil ->
        {:ok, socket |> put_flash(:error, "No such person") |> push_navigate(to: ~p"/people")}

      person ->
        companies = ContractCall.rows(socket, "crm.list_companies")

        {:ok,
         socket
         |> assign(:page_title, Records.person_name(person))
         |> assign(:company_options, CrmWeb.PeopleLive.company_options(companies))
         |> RecordTabs.mount(:person, id)}
    end
  end

  defp load(socket) do
    id = socket.assigns.person_id
    person = ContractCall.row(socket, "crm.find_person", %{person_id: id})

    company =
      person && person.company_id &&
        ContractCall.row(socket, "crm.find_company", %{company_id: person.company_id})

    opportunities =
      socket
      |> ContractCall.rows("crm.list_opportunities")
      |> Enum.filter(&(&1.point_of_contact_id == id))

    socket
    |> assign(:person, person)
    |> assign(:company, company)
    |> assign(:opportunities, opportunities)
  end

  @impl true
  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, form: edit_form(socket.assigns.person))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :editing, false)}

  def handle_event("save", %{"person" => params}, socket) do
    person = socket.assigns.person

    input = %{
      person_id: person.person_id,
      name: %{
        first_name: Records.blank(params["first_name"]),
        last_name: Records.blank(params["last_name"])
      },
      emails: emails(person.emails, params["email"]),
      phones: phones(person.phones, params["phone"]),
      job_title: Records.blank(params["job_title"]),
      linkedin_link: Records.links(person.linkedin_link, params["linkedin"])
    }

    case ContractCall.command(socket, "crm.edit_person", input) do
      {:ok, _receipt} ->
        {:noreply,
         socket |> put_flash(:info, "Person changed") |> assign(:editing, false) |> load()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :person))}
    end
  end

  def handle_event("move", %{"company_id" => company}, socket),
    do:
      command(
        socket,
        "crm.move_person_to_company",
        %{person_id: socket.assigns.person_id, company_id: Records.blank(company)},
        "Company changed"
      )

  def handle_event("delete", _params, socket),
    do:
      command(
        socket,
        "crm.delete_person",
        %{person_id: socket.assigns.person_id},
        "Person deleted to the trash"
      )

  def handle_event("restore", _params, socket),
    do:
      command(
        socket,
        "crm.restore_person",
        %{person_id: socket.assigns.person_id},
        "Person restored"
      )

  def handle_event("destroy", _params, socket) do
    case ContractCall.command(socket, "crm.destroy_person", %{person_id: socket.assigns.person_id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Person deleted for good")
         |> push_navigate(to: ~p"/people?trash=true")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _receipt} ->
        {:noreply, socket |> put_flash(:info, done) |> load() |> RecordTabs.load()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  # The additional emails and phones stay as they were: the page changes the primary ones.
  defp emails(emails, email) do
    case {Records.blank(email), emails} do
      {nil, nil} -> nil
      {email, emails} -> (Records.to_map(emails) || %{}) |> Map.put(:primary_email, email)
    end
  end

  defp phones(phones, phone) do
    case {Records.blank(phone), phones} do
      {nil, nil} -> nil
      {phone, phones} -> (Records.to_map(phones) || %{}) |> Map.put(:primary_phone_number, phone)
    end
  end

  defp edit_form(person) do
    to_form(
      %{
        "first_name" => Records.get(person.name, :first_name),
        "last_name" => Records.get(person.name, :last_name),
        "email" => Records.get(person.emails, :primary_email),
        "phone" => Records.get(person.phones, :primary_phone_number),
        "job_title" => person.job_title,
        "linkedin" => Records.url(person.linkedin_link)
      },
      as: :person
    )
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.person.deleted_at != nil)

    ~H"""
    <Layouts.crm flash={@flash} current={:people} favorites={@favorites}>
      <.record_title eyebrow="Person" title={Records.person_name(@person)} deleted={@deleted}>
        <:actions>
          <.favorite_button kind="person" id={@person_id} favorites={@favorite_keys} />
          <.button
            :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_person")}
            id="edit-person"
            phx-click="edit"
          >
            Edit
          </.button>
          <.button
            :if={!@deleted && ContractCall.can?(@actor, "crm.delete_person")}
            id="delete-person"
            phx-click="delete"
            data-confirm="Delete this person to the trash?"
          >
            Delete
          </.button>
          <.button
            :if={@deleted && ContractCall.can?(@actor, "crm.restore_person")}
            id="restore-person"
            phx-click="restore"
            variant="primary"
          >
            Restore
          </.button>
          <.button
            :if={@deleted && ContractCall.can?(@actor, "crm.destroy_person")}
            id="destroy-person"
            phx-click="destroy"
            data-confirm="Delete this for good? It cannot be restored."
            class="btn btn-error btn-soft"
          >
            Delete for good
          </.button>
        </:actions>
      </.record_title>

      <.form
        :if={@editing}
        for={@form}
        id="person-form"
        phx-submit="save"
        class="grid gap-3 rounded border border-line-faint bg-surface-1 p-4 sm:grid-cols-2"
      >
        <.input field={@form[:first_name]} label="First name" />
        <.input field={@form[:last_name]} label="Last name" />
        <.input field={@form[:email]} type="email" label="Email" />
        <.input field={@form[:phone]} label="Phone" />
        <.input field={@form[:job_title]} label="Job title" />
        <.input field={@form[:linkedin]} label="LinkedIn" />
        <div class="flex gap-2 sm:col-span-2">
          <.button id="person-form-submit" variant="primary">Save</.button>
          <.button type="button" phx-click="cancel">Cancel</.button>
        </div>
      </.form>

      <.list :if={!@editing}>
        <:item title="Email">{Records.get(@person.emails, :primary_email)}</:item>
        <:item title="Phone">{Records.get(@person.phones, :primary_phone_number)}</:item>
        <:item title="Job title">{@person.job_title}</:item>
        <:item title="LinkedIn">{Records.url(@person.linkedin_link)}</:item>
        <:item title="Company">
          <.link :if={@company} navigate={~p"/companies/#{@company.company_id}"} id="person-company">
            {Records.name(@company.name, "Unnamed company")}
          </.link>
          <span :if={!@company} class="text-fg-tertiary">None</span>
          <.form
            :if={!@deleted && ContractCall.can?(@actor, "crm.move_person_to_company")}
            for={%{}}
            id="move-person"
            phx-change="move"
            class="mt-2 w-64"
          >
            <.input
              type="select"
              name="company_id"
              value={@person.company_id || ""}
              options={@company_options}
            />
          </.form>
        </:item>
        <:item title="Added">{Records.at(@person.added_at)}</:item>
      </.list>

      <section class="space-y-2">
        <h2 class="eh-h3">Point of contact of</h2>
        <.empty :if={@opportunities == []} id="person-opportunities-empty">
          No opportunities.
        </.empty>
        <ul id="person-opportunities" class="space-y-1">
          <li :for={o <- @opportunities} id={"person-opportunity-#{o.opportunity_id}"}>
            <.link navigate={~p"/opportunities/#{o.opportunity_id}"} class="eh-body">
              {Records.name(o.name, "Unnamed opportunity")}
            </.link>
            <span class="badge">{CrmWeb.Live.Labels.stage(o.stage)}</span>
          </li>
        </ul>
      </section>

      <RecordTabs.tabs
        tab={@tab}
        rows={@tab_rows}
        actor={@actor}
        note_form={@note_form}
        task_form={@task_form}
        files={@files}
        uploads={@uploads}
        files_trash={@files_trash}
        files_title={@files_title}
      />
    </Layouts.crm>
    """
  end
end
