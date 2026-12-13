defmodule CrmWeb.PeopleLive do
  @moduledoc """
  The people, as a table: searched by name, email and job title, filtered by company, sorted by
  a column, and the trash, from where a person is restored. A person is added here. A row opens
  the person in a panel beside the table (`?preview=<id>`), read with `crm.find_person`, so it
  shows them whatever the list's filters; opening or closing it leaves the list as it is, and
  the panel opens their own page.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @sorts ~w(name email company job added)

  @impl true
  def mount(_params, _session, socket) do
    companies = ContractCall.rows(socket, "crm.list_companies")

    {:ok,
     socket
     |> assign(:page_title, "People")
     |> assign(:adding, socket.assigns.open_create?)
     |> assign(:form, blank_form())
     |> assign(:companies, Map.new(companies, &{&1.company_id, &1.name}))
     |> assign(:company_options, company_options(companies))
     |> stream_configure(:people, dom_id: &"person-#{&1.person_id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    list = Map.take(params, ~w(q sort dir trash company))

    socket =
      if socket.assigns[:params] == list,
        do: socket,
        else:
          socket
          |> assign(:trash, params["trash"] == "true")
          |> assign(:q, params["q"] || "")
          |> assign(:company, Records.blank(params["company"]))
          |> assign(:sort, if(params["sort"] in @sorts, do: params["sort"], else: "name"))
          |> assign(:dir, if(params["dir"] == "desc", do: "desc", else: "asc"))
          |> assign(:params, list)
          |> load()

    id = Records.blank(params["preview"])

    {:noreply,
     if(socket.assigns[:preview_id] == id and Map.has_key?(socket.assigns, :previewed),
       do: socket,
       else: preview(socket, id)
     )}
  end

  # The person the panel shows, read again only when another is opened, or after a command.
  defp preview(socket, nil),
    do: assign(socket, preview_id: nil, previewed: nil, previewed_company: nil)

  defp preview(socket, id) do
    person = ContractCall.row(socket, "crm.find_person", %{person_id: id})

    assign(socket,
      preview_id: id,
      previewed: person,
      previewed_company: person && company_name(socket, person.company_id)
    )
  end

  # The panel's company, by its own query: the list's names leave out a company in the trash.
  defp company_name(_socket, nil), do: nil

  defp company_name(socket, id) do
    case ContractCall.row(socket, "crm.find_company", %{company_id: id}) do
      nil -> nil
      company -> Records.name(company.name, "Unnamed company")
    end
  end

  defp load(socket) do
    %{trash: trash, q: q, sort: sort, dir: dir, company: company} = socket.assigns

    rows =
      socket
      |> ContractCall.rows("crm.list_people", %{in_trash: trash, company_id: company})
      |> Records.search(q, &[Records.person_name(&1), email(&1), &1.job_title])
      |> Records.sort(key(sort, socket.assigns.companies), dir)

    socket |> assign(:count, length(rows)) |> stream(:people, rows, reset: true)
  end

  defp key("name", _companies), do: &Records.person_name/1
  defp key("email", _companies), do: &email/1
  defp key("company", companies), do: &companies[&1.company_id]
  defp key("job", _companies), do: & &1.job_title
  defp key("added", _companies), do: & &1.added_at

  defp email(person), do: Records.get(person.emails, :primary_email)

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: path(Map.put(socket.assigns.params, "q", q)))}

  def handle_event("filter", %{"company" => company}, socket),
    do:
      {:noreply, push_patch(socket, to: path(Map.put(socket.assigns.params, "company", company)))}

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
         |> load()
         |> preview(socket.assigns.preview_id)}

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
         |> load()
         |> preview(socket.assigns.preview_id)}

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
      <:title icon="hero-users" count={@count}>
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
        <.toolbar id="people-toolbar" q={@q} trash={@trash} path={~p"/people"} params={@params}>
          <.form for={%{}} id="people-filter" phx-change="filter">
            <.input
              type="select"
              name="company"
              value={@company || ""}
              options={[{"Every company", ""} | tl(@company_options)]}
              class="select select-sm h-9"
            />
          </.form>
        </.toolbar>
      </:toolbar>

      <.form_panel :if={@adding} title="New person">
        <.form for={@form} id="person-form" phx-submit="add" class="grid gap-x-4 sm:grid-cols-2">
          <.input field={@form[:first_name]} label="First name" />
          <.input field={@form[:last_name]} label="Last name" />
          <.input field={@form[:email]} type="email" label="Email" />
          <.input field={@form[:phone]} label="Phone" />
          <.input field={@form[:job_title]} label="Job title" />
          <.input
            field={@form[:company_id]}
            type="select"
            label="Company"
            options={@company_options}
          />
          <div class="flex gap-2 pt-2 sm:col-span-2">
            <.button id="person-form-submit" variant="primary">Add</.button>
            <.button type="button" phx-click="toggle_add">Cancel</.button>
          </div>
        </.form>
      </.form_panel>

      <.empty :if={@count == 0} id="people-empty">
        {if(@trash, do: "The trash is empty.", else: "Nobody matches.")}
      </.empty>

      <div :if={@count > 0 || @previewed} class="flex flex-wrap items-start gap-4">
        <div :if={@count > 0} class="min-w-0 flex-[999_1_480px]">
          <.table
            id="people"
            rows={@streams.people}
            sorting={%{sort: @sort, dir: @dir, path: ~p"/people", params: @params}}
            row_click={fn {_id, p} -> JS.patch(path(Map.put(@params, "preview", p.person_id))) end}
          >
            <:col :let={{_id, person}} label="Name" sort="name">
              <.record_name name={Records.person_name(person)} shape={:round} />
            </:col>
            <:col :let={{_id, person}} label="Email" sort="email">
              <span class="text-fg-secondary">{email(person)}</span>
            </:col>
            <:col :let={{_id, person}} label="Company" sort="company">
              <span :if={@companies[person.company_id]} class="inline-flex items-center gap-1.5">
                <.initial label={@companies[person.company_id]} />{@companies[person.company_id]}
              </span>
            </:col>
            <:col :let={{_id, person}} label="Job title" sort="job">{person.job_title}</:col>
            <:col :let={{_id, person}} label="Added" sort="added" num>
              {Records.day(person.added_at)}
            </:col>
            <:action :let={{_id, person}}>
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
          </.table>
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
            <.link
              :if={@previewed_company}
              navigate={~p"/companies/#{@previewed.company_id}"}
              class="inline-flex items-center gap-1.5 hover:underline"
            >
              <.initial label={@previewed_company} />{@previewed_company}
            </.link>
          </:field>
          <:field icon="hero-calendar" label="Added">
            <span class="text-[12px] tabular-nums">{Records.day(@previewed.added_at)}</span>
          </:field>
        </.preview>
      </div>
    </Layouts.crm>
    """
  end
end
