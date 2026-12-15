defmodule CrmWeb.CompanyLive do
  @moduledoc """
  A company's page: its details, changed in place; its account owner; its people and
  opportunities; and its timeline, notes, tasks, emails and meetings (`CrmWeb.Live.RecordTabs`).
  From here it is deleted to the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.{AccountContext, ContractCall, QualificationPanel}
  alias CrmWeb.Live.{DirectoryRecord, Records, RecordTabs}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket =
      socket
      |> DirectoryRecord.attach(:company, id)
      |> assign(:company_id, id)
      |> assign(:editing, false)
      |> QualificationPanel.attach()
      |> load()

    case socket.assigns.company do
      nil ->
        {:ok, socket |> put_flash(:error, "No such company")}

      company ->
        {:ok,
         socket
         |> assign(:page_title, Records.name(company.name, "Company"))
         |> RecordTabs.mount(:company, id)}
    end
  end

  @impl true
  def handle_params(_, uri, socket), do: {:noreply, DirectoryRecord.open(socket, uri)}

  defp load(socket) do
    id = socket.assigns.company_id

    socket
    |> assign(:account, AccountContext.load(socket))
    |> assign(:account_message, nil)
    |> assign(:company, ContractCall.row(socket, "crm.find_company", %{company_id: id}))
    |> QualificationPanel.refresh()
    |> assign(:people, DirectoryRecord.related(socket, "crm.list_people", %{company_id: id}))
    |> assign(
      :opportunities,
      DirectoryRecord.related(socket, "crm.list_opportunities", %{company_id: id})
    )
  end

  @impl true
  def handle_event(event, params, socket)
      when event in ~w(reload-qualification draft-qualification save-qualification) do
    updated = QualificationPanel.handle(socket, event, params)

    if event == "draft-qualification",
      do: {:noreply, updated},
      else: {:noreply, DirectoryRecord.refresh(updated)}
  end

  def handle_event(event, params, socket)
      when event in ~w(save-account draft-account reload-account) do
    {account, message} = AccountContext.handle(socket, event, params)
    {:noreply, assign(socket, account: account, account_message: message)}
  end

  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, form: edit_form(socket.assigns.company))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :editing, false)}

  def handle_event("save", %{"company" => params}, socket) do
    company = socket.assigns.company

    input = %{
      company_id: company.company_id,
      name: Records.blank(params["name"]),
      domain_name: Records.links(company.domain_name, params["domain"]),
      linkedin_link: Records.links(company.linkedin_link, params["linkedin"]),
      address: address(company.address, params),
      annual_revenue: Records.money(params["revenue"], params["currency"])
    }

    case ContractCall.command(socket, "crm.edit_company", input) do
      {:ok, _receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, "Company changed")
         |> assign(:editing, false)
         |> load()
         |> DirectoryRecord.refresh()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :company))}
    end
  end

  def handle_event("owner", %{"to" => to}, socket) do
    owner = if to == "me", do: socket.assigns.actor.subject

    command(
      socket,
      "crm.assign_account_owner",
      %{company_id: socket.assigns.company_id, account_owner_id: owner},
      "Account owner changed"
    )
  end

  def handle_event("delete", _params, socket),
    do:
      command(
        socket,
        "crm.delete_company",
        %{company_id: socket.assigns.company_id},
        "Company deleted to the trash"
      )

  def handle_event("restore", _params, socket),
    do:
      command(
        socket,
        "crm.restore_company",
        %{company_id: socket.assigns.company_id},
        "Company restored"
      )

  def handle_event("destroy", _params, socket) do
    case ContractCall.command(socket, "crm.destroy_company", %{
           company_id: socket.assigns.company_id
         }) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Company deleted for good")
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

  defp address(address, params) do
    case {Records.blank(params["city"]), Records.blank(params["country"]), address} do
      {nil, nil, nil} ->
        nil

      {city, country, address} ->
        (Records.to_map(address) || %{}) |> Map.merge(%{city: city, country: country})
    end
  end

  defp edit_form(company) do
    to_form(
      %{
        "name" => company.name,
        "domain" => Records.url(company.domain_name),
        "linkedin" => Records.url(company.linkedin_link),
        "city" => Records.get(company.address, :city),
        "country" => Records.get(company.address, :country),
        "revenue" => Records.amount(company.annual_revenue),
        "currency" => Records.get(company.annual_revenue, :currency_code) || ""
      },
      as: :company
    )
  end

  @impl true
  def render(%{record_denied: true} = assigns), do: DirectoryRecord.denied(assigns)

  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.company.deleted_at != nil)

    ~H"""
    <Layouts.crm
      flash={@flash}
      palette={@palette}
      navigation={@navigation}
      favorites={@favorites}
      flush
    >
      <:title back={@directory_back} parent="Companies">
        {Records.name(@company.name, "Unnamed company")}
      </:title>
      <:actions>
        <DirectoryRecord.controls links={@record_links} base={@base} />
        <.favorite_button kind="company" id={@company_id} favorites={@favorite_keys} />
        <.button
          :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_company")}
          id="edit-company"
          phx-click="edit"
        >
          <.icon name="hero-pencil-square" /> Edit
        </.button>
        <.button
          :if={!@deleted && ContractCall.can?(@actor, "crm.delete_company")}
          id="delete-company"
          phx-click="delete"
          data-confirm="Delete this company to the trash?"
          class="btn btn-ghost"
        >
          <.icon name="hero-trash" /> Delete
        </.button>
        <.button
          :if={@deleted && ContractCall.can?(@actor, "crm.restore_company")}
          id="restore-company"
          phx-click="restore"
          variant="primary"
        >
          Restore
        </.button>
        <.button
          :if={@deleted && ContractCall.can?(@actor, "crm.destroy_company")}
          id="destroy-company"
          phx-click="destroy"
          data-confirm="Delete this for good? It cannot be restored."
          class="btn btn-error btn-soft"
        >
          Delete for good
        </.button>
      </:actions>

      <.record_page
        name={Records.name(@company.name, "Unnamed company")}
        meta={Records.added_and_changed(@company)}
        deleted={@deleted}
      >
        <:aside>
          <.form :if={@editing} for={@form} id="company-form" phx-submit="save" class="px-2">
            <.input field={@form[:name]} label="Name" />
            <.input field={@form[:domain]} label="Domain" />
            <.input field={@form[:linkedin]} label="LinkedIn" />
            <div class="flex gap-2">
              <div class="flex-1">
                <.input field={@form[:revenue]} label="Annual revenue" inputmode="decimal" />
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
            <.input field={@form[:city]} label="City" />
            <.input field={@form[:country]} label="Country" />
            <div class="flex gap-2 pt-2">
              <.button id="company-form-submit" variant="primary">Save</.button>
              <.button type="button" phx-click="cancel">Cancel</.button>
            </div>
          </.form>

          <.fields :if={!@editing}>
            <:field label="Domain" icon="hero-globe-alt">{Records.url(@company.domain_name)}</:field>
            <:field label="LinkedIn" icon="hero-link">{Records.url(@company.linkedin_link)}</:field>
            <:field label="Revenue" icon="hero-banknotes">
              <span class="text-[12px] tabular-nums">{Records.money(@company.annual_revenue)}</span>
            </:field>
            <:field label="Address" icon="hero-map-pin">
              {[Records.get(@company.address, :city), Records.get(@company.address, :country)]
              |> Enum.reject(&is_nil/1)
              |> Enum.join(", ")}
            </:field>
            <:field label="Account owner" icon="hero-user-circle">
              <span id="company-owner" class="eh-record text-fg-secondary">
                {@company.account_owner_id || "Nobody"}
              </span>
              <span
                :if={!@deleted && ContractCall.can?(@actor, "crm.assign_account_owner")}
                class="mt-1 flex flex-wrap gap-1"
              >
                <button
                  :if={@company.account_owner_id != @actor.subject}
                  id="owner-me"
                  type="button"
                  phx-click="owner"
                  phx-value-to="me"
                  class="btn btn-ghost btn-xs"
                >
                  Make me the owner
                </button>
                <button
                  :if={@company.account_owner_id}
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
            module={CrmWeb.BookingPanel}
            id="company-orders"
            session={@session}
            company={@company_id}
          />
          <QualificationPanel.panel state={@qualification} message={@qualification_message} />
          <AccountContext.panel :if={!@deleted} account={@account} message={@account_message} />

          <p :if={@people == :unavailable} role="status">People unavailable.</p>
          <.related
            :if={is_list(@people)}
            id="company-people-section"
            label="People"
            count={length(@people)}
          >
            <.empty :if={@people == []} id="company-people-empty">Nobody works here yet.</.empty>
            <ul id="company-people" class="flex flex-col">
              <li :for={person <- @people} id={"company-person-#{person.person_id}"}>
                <.link
                  navigate={~p"/people/#{person.person_id}"}
                  class="flex items-center gap-2.5 rounded-md px-2 py-1.5 hover:bg-surface-2"
                >
                  <.initial label={Records.person_name(person)} shape={:round} />
                  <span class="flex min-w-0 flex-col">
                    <span class="truncate font-medium">{Records.person_name(person)}</span>
                    <span :if={person.job_title} class="truncate text-[12px] text-fg-tertiary">
                      {person.job_title}
                    </span>
                  </span>
                </.link>
              </li>
            </ul>
          </.related>

          <p :if={@opportunities == :unavailable} role="status">Opportunities unavailable.</p>
          <.related
            :if={is_list(@opportunities)}
            id="company-opportunities-section"
            label="Opportunities"
            count={length(@opportunities)}
          >
            <.empty :if={@opportunities == []} id="company-opportunities-empty">
              No opportunities yet.
            </.empty>
            <ul id="company-opportunities" class="flex flex-col">
              <li
                :for={opportunity <- @opportunities}
                id={"company-opportunity-#{opportunity.opportunity_id}"}
              >
                <.link
                  navigate={~p"/opportunities/#{opportunity.opportunity_id}"}
                  class="flex items-center justify-between gap-3 rounded-md px-2 py-1.5 hover:bg-surface-2"
                >
                  <span class="truncate">
                    {Records.name(opportunity.name, "Unnamed opportunity")}
                  </span>
                  <span class="shrink-0 text-[12px] tabular-nums text-fg-secondary">
                    {[
                      Records.money(opportunity.amount),
                      CrmWeb.Live.Labels.stage(opportunity.stage)
                    ]
                    |> Enum.reject(&is_nil/1)
                    |> Enum.join(" · ")}
                  </span>
                </.link>
              </li>
            </ul>
          </.related>
          <.live_component
            :if={!@deleted}
            module={CrmWeb.ExplanationPanel}
            id="calculations"
            session={@session}
            subject={@actor.subject}
            record={{:company, @company_id}}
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
