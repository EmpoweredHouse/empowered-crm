defmodule CrmWeb.CompanyLive do
  @moduledoc """
  A company's page: its details, changed in place; its account owner; its people and
  opportunities; and its timeline, notes, tasks, emails and meetings (`CrmWeb.Live.RecordTabs`).
  From here it is deleted to the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Records, RecordTabs}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(:company_id, id) |> assign(:editing, false) |> load()

    case socket.assigns.company do
      nil ->
        {:ok, socket |> put_flash(:error, "No such company") |> push_navigate(to: ~p"/companies")}

      company ->
        {:ok,
         socket
         |> assign(:page_title, Records.name(company.name, "Company"))
         |> RecordTabs.mount(:company, id)}
    end
  end

  defp load(socket) do
    id = socket.assigns.company_id

    socket
    |> assign(:company, ContractCall.row(socket, "crm.find_company", %{company_id: id}))
    |> assign(:people, ContractCall.rows(socket, "crm.list_people", %{company_id: id}))
    |> assign(
      :opportunities,
      ContractCall.rows(socket, "crm.list_opportunities", %{company_id: id})
    )
  end

  @impl true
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
         socket |> put_flash(:info, "Company changed") |> assign(:editing, false) |> load()}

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
         |> push_navigate(to: ~p"/companies?trash=true")}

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
        "currency" => Records.get(company.annual_revenue, :currency_code) || "USD"
      },
      as: :company
    )
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.company.deleted_at != nil)

    ~H"""
    <Layouts.crm flash={@flash} current={:companies} favorites={@favorites}>
      <.record_title
        eyebrow="Company"
        title={Records.name(@company.name, "Unnamed company")}
        deleted={@deleted}
      >
        <:actions>
          <.favorite_button kind="company" id={@company_id} favorites={@favorite_keys} />
          <.button
            :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_company")}
            id="edit-company"
            phx-click="edit"
          >
            Edit
          </.button>
          <.button
            :if={!@deleted && ContractCall.can?(@actor, "crm.delete_company")}
            id="delete-company"
            phx-click="delete"
            data-confirm="Delete this company to the trash?"
          >
            Delete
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
      </.record_title>

      <.form
        :if={@editing}
        for={@form}
        id="company-form"
        phx-submit="save"
        class="grid gap-3 rounded border border-line-faint bg-surface-1 p-4 sm:grid-cols-2"
      >
        <.input field={@form[:name]} label="Name" />
        <.input field={@form[:domain]} label="Domain" />
        <.input field={@form[:linkedin]} label="LinkedIn" />
        <div class="flex gap-2">
          <.input field={@form[:revenue]} label="Annual revenue" inputmode="decimal" />
          <.input field={@form[:currency]} label="Currency" maxlength="3" class="input w-20" />
        </div>
        <.input field={@form[:city]} label="City" />
        <.input field={@form[:country]} label="Country" />
        <div class="flex gap-2 sm:col-span-2">
          <.button id="company-form-submit" variant="primary">Save</.button>
          <.button type="button" phx-click="cancel">Cancel</.button>
        </div>
      </.form>

      <.list :if={!@editing}>
        <:item title="Domain">{Records.url(@company.domain_name)}</:item>
        <:item title="LinkedIn">{Records.url(@company.linkedin_link)}</:item>
        <:item title="Annual revenue">{Records.money(@company.annual_revenue)}</:item>
        <:item title="Address">
          {[Records.get(@company.address, :city), Records.get(@company.address, :country)]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(", ")}
        </:item>
        <:item title="Account owner">
          <span id="company-owner" class="eh-record">{@company.account_owner_id || "Nobody"}</span>
          <span :if={!@deleted && ContractCall.can?(@actor, "crm.assign_account_owner")}>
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
        </:item>
        <:item title="Added">{Records.at(@company.added_at)}</:item>
      </.list>

      <section class="grid gap-6 md:grid-cols-2">
        <div class="space-y-2">
          <h2 class="eh-h3">People</h2>
          <.empty :if={@people == []} id="company-people-empty">Nobody works here yet.</.empty>
          <ul id="company-people" class="space-y-1">
            <li :for={person <- @people} id={"company-person-#{person.person_id}"}>
              <.link navigate={~p"/people/#{person.person_id}"} class="eh-body">
                {Records.person_name(person)}
              </.link>
              <span class="eh-caption text-fg-tertiary">{person.job_title}</span>
            </li>
          </ul>
        </div>
        <div class="space-y-2">
          <h2 class="eh-h3">Opportunities</h2>
          <.empty :if={@opportunities == []} id="company-opportunities-empty">
            No opportunities yet.
          </.empty>
          <ul id="company-opportunities" class="space-y-1">
            <li
              :for={opportunity <- @opportunities}
              id={"company-opportunity-#{opportunity.opportunity_id}"}
            >
              <.link navigate={~p"/opportunities/#{opportunity.opportunity_id}"} class="eh-body">
                {Records.name(opportunity.name, "Unnamed opportunity")}
              </.link>
              <span class="badge">{CrmWeb.Live.Labels.stage(opportunity.stage)}</span>
            </li>
          </ul>
        </div>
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
