defmodule CrmWeb.PersonLive do
  @moduledoc """
  A person's page: their details, changed in place; the company they work at, which they are
  moved to and out of; the opportunities they are the point of contact of; and their timeline,
  notes, tasks, emails and meetings (`CrmWeb.Live.RecordTabs`). From here they are deleted to
  the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{DirectoryRecord, Records, RecordTabs}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket =
      socket
      |> DirectoryRecord.attach(:person, id)
      |> assign(:person_id, id)
      |> assign(:editing, false)
      |> load()

    case socket.assigns.person do
      nil ->
        {:ok, socket |> put_flash(:error, "No such person")}

      person ->
        companies = ContractCall.rows(socket, "crm.list_companies")

        {:ok,
         socket
         |> assign(:page_title, Records.person_name(person))
         |> assign(:company_options, CrmWeb.PeopleLive.company_options(companies))
         |> RecordTabs.mount(:person, id)}
    end
  end

  @impl true
  def handle_params(_, uri, socket), do: {:noreply, DirectoryRecord.open(socket, uri)}

  defp load(socket) do
    id = socket.assigns.person_id
    person = ContractCall.row(socket, "crm.find_person", %{person_id: id})

    company =
      person && person.company_id &&
        ContractCall.row(socket, "crm.find_company", %{company_id: person.company_id})

    opportunities =
      case DirectoryRecord.related(socket, "crm.list_opportunities", %{}) do
        rows when is_list(rows) -> Enum.filter(rows, &(&1.point_of_contact_id == id))
        failure -> failure
      end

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
         socket
         |> put_flash(:info, "Person changed")
         |> assign(:editing, false)
         |> load()
         |> DirectoryRecord.refresh()}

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
         |> DirectoryRecord.destroyed()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, done)
         |> load()
         |> RecordTabs.load()
         |> DirectoryRecord.refresh()}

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
  def render(%{record_denied: true} = assigns), do: DirectoryRecord.denied(assigns)

  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.person.deleted_at != nil)

    ~H"""
    <Layouts.crm
      flash={@flash}
      palette={@palette}
      navigation={@navigation}
      favorites={@favorites}
      flush
    >
      <:title back={@directory_back} parent="People">{Records.person_name(@person)}</:title>
      <:actions>
        <DirectoryRecord.controls links={@record_links} base={@base} />
        <.favorite_button kind="person" id={@person_id} favorites={@favorite_keys} />
        <.button
          :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_person")}
          id="edit-person"
          phx-click="edit"
        >
          <.icon name="hero-pencil-square" /> Edit
        </.button>
        <.button
          :if={!@deleted && ContractCall.can?(@actor, "crm.delete_person")}
          id="delete-person"
          phx-click="delete"
          data-confirm="Delete this person to the trash?"
          class="btn btn-ghost"
        >
          <.icon name="hero-trash" /> Delete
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

      <.record_page
        name={Records.person_name(@person)}
        shape={:round}
        meta={Records.added_and_changed(@person)}
        deleted={@deleted}
      >
        <:aside>
          <.form :if={@editing} for={@form} id="person-form" phx-submit="save" class="px-2">
            <.input field={@form[:first_name]} label="First name" />
            <.input field={@form[:last_name]} label="Last name" />
            <.input field={@form[:email]} type="email" label="Email" />
            <.input field={@form[:phone]} label="Phone" />
            <.input field={@form[:job_title]} label="Job title" />
            <.input field={@form[:linkedin]} label="LinkedIn" />
            <div class="flex gap-2 pt-2">
              <.button id="person-form-submit" variant="primary">Save</.button>
              <.button type="button" phx-click="cancel">Cancel</.button>
            </div>
          </.form>

          <.fields :if={!@editing}>
            <:field label="Email" icon="hero-envelope">
              {Records.get(@person.emails, :primary_email)}
            </:field>
            <:field label="Phone" icon="hero-phone">
              {Records.get(@person.phones, :primary_phone_number)}
            </:field>
            <:field label="Job title" icon="hero-briefcase">{@person.job_title}</:field>
            <:field label="LinkedIn" icon="hero-link">{Records.url(@person.linkedin_link)}</:field>
            <:field label="Company" icon="hero-building-office-2">
              <.link
                :if={@company}
                navigate={~p"/companies/#{@company.company_id}"}
                id="person-company"
                class="inline-flex items-center gap-1.5 hover:underline"
              >
                <.initial label={Records.name(@company.name, "Unnamed company")} />
                {Records.name(@company.name, "Unnamed company")}
              </.link>
              <span :if={!@company} class="text-fg-tertiary">{if @person.company_id,
                do: "Unavailable",
                else: "None"}</span>
              <.form
                :if={!@deleted && ContractCall.can?(@actor, "crm.move_person_to_company")}
                for={%{}}
                id="move-person"
                phx-change="move"
                class="mt-1.5 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
              >
                <.input
                  type="select"
                  name="company_id"
                  value={@person.company_id || ""}
                  options={@company_options}
                  aria-label="Move to a company"
                  class="select select-sm w-full"
                />
              </.form>
            </:field>
          </.fields>

          <p :if={@opportunities == :unavailable} role="status">Opportunities unavailable.</p>
          <.related
            :if={is_list(@opportunities)}
            id="person-opportunities-section"
            label="Point of contact of"
            count={length(@opportunities)}
          >
            <.empty :if={@opportunities == []} id="person-opportunities-empty">
              No opportunities.
            </.empty>
            <ul id="person-opportunities" class="flex flex-col">
              <li :for={o <- @opportunities} id={"person-opportunity-#{o.opportunity_id}"}>
                <.link
                  navigate={~p"/opportunities/#{o.opportunity_id}"}
                  class="flex items-center justify-between gap-3 rounded-md px-2 py-1.5 hover:bg-surface-2"
                >
                  <span class="truncate">{Records.name(o.name, "Unnamed opportunity")}</span>
                  <.chip>{CrmWeb.Live.Labels.stage(o.stage)}</.chip>
                </.link>
              </li>
            </ul>
          </.related>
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
