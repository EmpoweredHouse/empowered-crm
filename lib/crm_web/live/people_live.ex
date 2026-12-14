defmodule CrmWeb.PeopleLive do
  @moduledoc """
  The people, as a table, board or calendar: searched by name, email and job title, filtered by company, sorted by
  a column, and the trash, from where a person is restored. A person is added here. A row opens
  the person in a panel beside the list (`?preview=<id>`), read with `crm.find_person`, so it
  shows them whatever the list's filters; opening or closing it leaves the list as it is, and
  the panel opens their own page.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  alias CrmWeb.DirectoryComponents
  alias CrmWeb.Live.DirectoryList

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket, page_title: "People", adding: socket.assigns.open_create?, form: blank_form())}
  end

  @impl true
  def handle_params(_params, uri, socket), do: {:noreply, DirectoryList.open(socket, uri)}

  @doc false
  @spec preview(Phoenix.LiveView.Socket.t(), String.t() | nil) :: Phoenix.LiveView.Socket.t()
  def preview(socket, id) do
    a = socket.assigns
    page = if id && id == a[:preview_id], do: a.deal_page, else: 1
    assign(socket, CrmWeb.PersonPreview.load(a, id, page))
  end

  defp owner(assigns) do
    ~H"""
    <span :if={@value == :unavailable} class="text-fg-secondary">Unavailable</span>
    <span :if={is_nil(@value)} class="text-fg-secondary">Unassigned</span>
    <.member :if={is_binary(@value)} id={@value} />
    """
  end

  defp contact(assigns) do
    ~H"""
    <span :if={!@value} class="text-fg-secondary">Unavailable</span>
    <span
      :if={@value}
      class="inline-flex flex-wrap items-center gap-1.5"
    >
      {Records.at(@value.last_contact_at) ||
        if(@value.freshness != :unavailable, do: "No visible contact")}
      <.chip>
        {Map.fetch!(
          %{current: "Current", stale: "Stale", unavailable: "Unavailable"},
          @value.freshness
        )}
      </.chip>
    </span>
    """
  end

  defp email(person), do: Records.get(person.emails, :primary_email)

  @impl true
  def handle_event("deal-page", %{"step" => step}, socket) when step in ["1", "-1"] do
    page = socket.assigns.deal_page + String.to_integer(step)

    if page in 1..1000 and is_list(socket.assigns.deals) do
      {:noreply, socket |> assign(deal_page: page) |> DirectoryList.reload()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle_add", _params, socket),
    do: {:noreply, assign(socket, adding: !socket.assigns.adding, form: blank_form())}

  def handle_event("add", %{"person" => params}, socket) do
    case ContractCall.command(socket, "crm.add_person", new_person(params)) do
      {:ok, receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, "Person added")
         |> push_navigate(to: ~p"/people/#{receipt.identity.person_id}")}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :person))}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.restore_person", %{person_id: id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Person restored")
         |> DirectoryList.reload()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("destroy", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.destroy_person", %{person_id: id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Person deleted for good")
         |> DirectoryList.reload()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  @doc false
  def new_person(params) do
    %{
      name: %{
        first_name: Records.blank(params["first_name"]),
        last_name: Records.blank(params["last_name"])
      },
      emails: emails(params["email"]),
      phones: phones(params["phone"]),
      job_title: Records.blank(params["job_title"]),
      linkedin_link: Records.links(nil, params["linkedin"]),
      company_id: Records.blank(params["company_id"])
    }
  end

  defp emails(email) do
    case Records.blank(email) do
      nil -> nil
      email -> %{primary_email: email}
    end
  end

  defp phones(phone) do
    case Records.blank(phone) do
      nil -> nil
      phone -> %{primary_phone_number: phone}
    end
  end

  @doc false
  def company_options(companies),
    do: [
      {"No company", ""}
      | for(c <- companies, do: {Records.name(c.name, "Unnamed company"), c.company_id})
    ]

  defp blank_form,
    do:
      to_form(
        %{
          "first_name" => "",
          "last_name" => "",
          "email" => "",
          "phone" => "",
          "job_title" => "",
          "linkedin" => "",
          "company_id" => ""
        },
        as: :person
      )

  defp path(params) do
    query = params |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
    if query == "", do: ~p"/people", else: "/people?" <> query
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-users">
        {if(@trash, do: "People in the trash", else: "People")}
      </:title>
      <:actions>
        <.button
          :if={!@trash && @navigation.can_create?}
          id="add-person"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Add a person
        </.button>
      </:actions>
      <:toolbar>
        <DirectoryComponents.controls
          id="people-toolbar"
          controls={@controls}
          opts={@opts}
          panel={@panel}
          draft={@draft}
          paused={@paused}
          shared={@shared}
          submission={@submission}
          shared_error={@shared_error}
          saved={@saved}
          repair={@repair}
          view_error={@view_error}
          issue={@issue}
          search_error={@search_error}
          lookup_error={@lookup_error}
          choices={@choices}
          companies={@companies}
          lookup={@lookup}
          lookup_page={@lookup_page}
        />
      </:toolbar>

      <.form_panel :if={@adding} title="New person">
        <.form for={@form} id="person-form" phx-submit="add" class="grid gap-x-4 sm:grid-cols-2">
          <.input field={@form[:first_name]} label="First name" />
          <.input field={@form[:last_name]} label="Last name" />
          <.input field={@form[:email]} type="email" label="Email" />
          <.input field={@form[:phone]} label="Phone" />
          <.input field={@form[:job_title]} label="Job title" />
          <.input
            :if={@opts.picker}
            field={@form[:company_id]}
            type="select"
            label="Company"
            options={[{"No company", ""} | @choices]}
          />
          <div class="flex gap-2 pt-2 sm:col-span-2">
            <.button id="person-form-submit" variant="primary">Add</.button>
            <.button type="button" phx-click="toggle_add">Cancel</.button>
          </div>
        </.form>
        <DirectoryComponents.lookup
          :if={@opts.picker}
          id="create-company-lookup"
          term={@lookup}
          error={@lookup_error}
          page={@lookup_page}
          choices={@choices}
        />
      </.form_panel>

      <div
        id="people-results"
        tabindex="-1"
        phx-hook=".PersonFocus"
        data-selected={@previewed && @preview_id}
      >
        <div :if={@preview_id && !@previewed} role="status" class="mb-3 text-sm">
          Person unavailable. <button class="btn btn-sm" phx-click="directory-retry">Retry</button>
          <.link patch={path(@params)} class="btn btn-sm">Close</.link>
        </div>
        <.empty :if={!@paused && @rows == []} id="people-empty">
          {if(@trash, do: "The trash is empty.", else: "Nobody matches.")}
        </.empty>

        <div
          :if={@rows != [] || @previewed || @controls.layout != "table"}
          class="flex flex-wrap items-start gap-4"
        >
          <div :if={@rows != [] || @controls.layout != "table"} class="min-w-0 flex-[999_1_480px]">
            <DirectoryComponents.results
              calendar={@calendar}
              controls={@controls}
              companies={@companies}
              id="people"
              rows={@rows}
              row_id={&"person-#{&1.person_id}"}
              sorting={%{sort: @controls.sort, dir: @controls.dir, event: "directory:header"}}
              row_click={fn p -> JS.patch(path(Map.put(@params, "preview", p.person_id))) end}
            >
              <:col :let={person} label="Name" sort="name">
                <.link
                  id={"open-person-#{person.person_id}"}
                  aria-controls={
                    if @previewed && @preview_id == person.person_id, do: "person-preview"
                  }
                  patch={path(Map.put(@params, "preview", person.person_id))}
                  class="inline-flex hover:underline"
                >
                  <.record_name name={Records.person_name(person)} shape={:round} />
                </.link>
              </:col>
              <:col :let={person} :if={"email" in @controls.columns} label="Email" sort="email">
                <span class="text-fg-secondary">{email(person)}</span>
              </:col>
              <:col :let={person} :if={"company" in @controls.columns} label="Company" sort="company">
                <span :if={!@companies[person.company_id]} class="text-fg-secondary">
                  {if person.company_id, do: "Unavailable", else: "Unassigned"}
                </span>
                <span :if={@companies[person.company_id]} class="inline-flex items-center gap-1.5">
                  <.initial label={@companies[person.company_id]} />{@companies[person.company_id]}
                </span>
              </:col>
              <:col :let={person} :if={"job" in @controls.columns} label="Job title" sort="job">
                {person.job_title}
              </:col>
              <:col :let={person} label="Owner">
                <.owner value={@owners[person.person_id]} />
              </:col>
              <:col :let={person} :if={!@trash} label="Last contact">
                <.contact value={@contacts[person.person_id]} />
              </:col>
              <:col :let={person} :if={"added" in @controls.columns} label="Added" sort="added" num>
                {Records.day(person.added_at)}
              </:col>
              <:col :let={record} :for={field <- @custom_columns} label={field.name}>
                <span class="text-fg-secondary">{Map.get(
                  @value_cells,
                  {field.field_id, record.person_id},
                  "Unavailable"
                )}</span>
              </:col>
              <:action :let={person} :if={@trash}>
                <.button
                  :if={@trash && ContractCall.can?(@actor, "crm.restore_person")}
                  id={"restore-#{person.person_id}"}
                  phx-click="restore"
                  phx-value-id={person.person_id}
                  class="btn btn-sm"
                >
                  Restore
                </.button>
                <.button
                  :if={@trash && ContractCall.can?(@actor, "crm.destroy_person")}
                  id={"destroy-#{person.person_id}"}
                  phx-click="destroy"
                  phx-value-id={person.person_id}
                  data-confirm="Delete this for good? It cannot be restored."
                  class="btn btn-sm btn-error btn-soft"
                >
                  Delete for good
                </.button>
              </:action>
            </DirectoryComponents.results>
          </div>
          <.preview
            :if={@previewed}
            id="person-preview"
            deleted={@previewed.deleted_at != nil}
            label="Person details"
            name={Records.person_name(@previewed)}
            shape={:round}
            open={~p"/people/#{@previewed.person_id}"}
            close={path(@params)}
          >
            <:field icon="hero-envelope" label="Email">{email(@previewed)}</:field>
            <:field icon="hero-phone" label="Phone">
              {Records.get(@previewed.phones, :primary_phone_number)}
            </:field>
            <:field icon="hero-briefcase" label="Job title">{@previewed.job_title}</:field>
            <:field icon="hero-link" label="LinkedIn">{Records.url(@previewed.linkedin_link)}</:field>
            <:field icon="hero-building-office-2" label="Company">
              <span :if={!@previewed_company}>{if @previewed.company_id,
                do: "Unavailable",
                else: "Unassigned"}</span>
              <.link
                :if={@previewed_company}
                navigate={~p"/companies/#{@previewed.company_id}"}
                class="inline-flex items-center gap-1.5 hover:underline"
              >
                <.initial label={@previewed_company} />{@previewed_company}
              </.link>
            </:field>
            <:field icon="hero-user" label="Owner"><.owner value={@owners[@preview_id]} /></:field>
            <:field :if={!@previewed.deleted_at} icon="hero-clock" label="Last contact">
              <.contact value={@contacts[@preview_id]} />
            </:field>
            <:field icon="hero-calendar" label="Added">
              <span class="text-[12px] tabular-nums">{Records.day(@previewed.added_at)}</span>
            </:field>
            <:section :if={@deals != nil} label="Opportunities · Point of contact">
              <p :if={@deals == :unavailable} role="status">Opportunities unavailable.</p>
              <p :if={@deals == []} class="text-fg-secondary">
                {if @deal_page == 1,
                  do: "No opportunities as point of contact.",
                  else: "No more opportunities."}
              </p>
              <.link
                :for={deal <- if(is_list(@deals), do: @deals, else: [])}
                navigate={~p"/opportunities/#{deal.opportunity_id}"}
                class="flex items-center justify-between gap-2 rounded-lg border border-line-faint px-3 py-2 hover:bg-surface-2"
              >
                <span class="truncate">{Records.name(deal.name, "Unnamed opportunity")}</span>
                <.chip>{CrmWeb.Live.Labels.stage(deal.stage)}</.chip>
              </.link>
              <div
                :if={is_list(@deals) && (@deal_page > 1 || length(@deals) == 25)}
                class="flex items-center justify-between gap-2"
              >
                <button
                  class="btn btn-sm"
                  phx-click="deal-page"
                  phx-value-step="-1"
                  disabled={@deal_page == 1}
                >Previous</button>
                Page {@deal_page}
                <button
                  class="btn btn-sm"
                  phx-click="deal-page"
                  phx-value-step="1"
                  disabled={length(@deals) < 25 || @deal_page == 1000}
                >Next</button>
              </div>
            </:section>
            <:section label="Details">
              <button id="person-retry" class="btn btn-sm self-start" phx-click="directory-retry"><.icon name="hero-arrow-path" />
              Refresh details</button>
            </:section>
          </.preview>
        </div>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".PersonFocus">
        export default {
          mounted() {
            this.remember = event => {
              const row = event.target.closest("tr, article")
              const link = row?.querySelector("a[id^='open-person-']")
              if (link && event.target.closest("a, td[phx-click]")) this.opener = link.id
            }
            this.escape = event => {
              if (event.key === "Escape" && !event.isComposing && !event.defaultPrevented &&
                  event.target.closest("#person-preview")) {
                event.preventDefault()
                this.el.querySelector("#preview-close")?.click()
              }
            }
            this.el.addEventListener("click", this.remember, true)
            this.el.addEventListener("keydown", this.escape)
            this.updated()
          },
          updated() {
            const id = this.el.dataset.selected
            if (id === this.selected) return
            const previous = this.selected
            this.selected = id
            requestAnimationFrame(() => {
              if (!this.el.isConnected || id !== this.selected) return
              if (id) {
                this.el.querySelector("#preview-close")?.focus()
                if (window.matchMedia("(max-width: 767px)").matches) {
                  this.el.querySelector("#person-preview")?.scrollIntoView({block: "start"})
                }
              } else if (previous) {
                const link = document.getElementById("open-person-" + previous)
                const fallback = document.querySelector("#directory-retry, #people-toolbar-search input")
                const opener = link && link.id === this.opener ? link : null
                const target = opener || fallback || this.el
                target.focus()
                this.opener = null
              }
            })
          },
          destroyed() {
            this.el.removeEventListener("click", this.remember, true)
            this.el.removeEventListener("keydown", this.escape)
          }
        }
      </script>
      <DirectoryComponents.pages
        :if={!@paused}
        controls={@controls}
        more={@more}
        count={length(@rows)}
      />
    </Layouts.crm>
    """
  end
end
