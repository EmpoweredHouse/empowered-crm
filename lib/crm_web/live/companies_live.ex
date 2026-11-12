defmodule CrmWeb.CompaniesLive do
  @moduledoc """
  The companies, as a table: searched by name and domain, sorted by a column, and the trash,
  from where a company is restored. A company is added here. A row opens the company in a panel
  beside the table (`?preview=<id>`), with its people and opportunities, each read for that
  company alone; opening or closing it leaves the list as it is, and the panel opens the
  company's own page.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @sorts ~w(name domain owner added)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Companies")
     |> assign(:adding, false)
     |> assign(:form, blank_form())
     |> stream_configure(:companies, dom_id: &"company-#{&1.company_id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    list = Map.take(params, ~w(q sort dir trash))

    socket =
      if socket.assigns[:params] == list,
        do: socket,
        else:
          socket
          |> assign(:trash, params["trash"] == "true")
          |> assign(:q, params["q"] || "")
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

  # The company the panel shows, with its people and opportunities, each left out (nil) when
  # the person's roles do not let them read it: nothing when the panel is closed, or the
  # company is gone. It is read again only when another is opened, or after a command.
  defp preview(socket, nil), do: assign(socket, preview_id: nil, previewed: nil)

  defp preview(socket, id) do
    company = ContractCall.row(socket, "crm.find_company", %{company_id: id})

    assign(socket,
      preview_id: id,
      previewed:
        company &&
          %{
            company: company,
            people: related(socket, "crm.list_people", id),
            opportunities: related(socket, "crm.list_opportunities", id)
          }
    )
  end

  defp related(socket, query, id) do
    if ContractCall.can?(socket.assigns.actor, query),
      do: ContractCall.rows(socket, query, %{company_id: id})
  end

  defp load(socket) do
    %{trash: trash, q: q, sort: sort, dir: dir} = socket.assigns

    rows =
      socket
      |> ContractCall.rows("crm.list_companies", %{in_trash: trash})
      |> Records.search(q, &[&1.name, Records.url(&1.domain_name)])
      |> Records.sort(key(sort), dir)

    socket |> assign(:count, length(rows)) |> stream(:companies, rows, reset: true)
  end

  defp key("name"), do: & &1.name
  defp key("domain"), do: &Records.url(&1.domain_name)
  defp key("owner"), do: & &1.account_owner_id
  defp key("added"), do: & &1.added_at

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: path(Map.put(socket.assigns.params, "q", q)))}

  def handle_event("toggle_add", _params, socket),
    do: {:noreply, assign(socket, adding: !socket.assigns.adding, form: blank_form())}

  def handle_event("add", %{"company" => params}, socket) do
    input = %{
      name: Records.blank(params["name"]),
      domain_name: Records.links(nil, params["domain"]),
      linkedin_link: Records.links(nil, params["linkedin"]),
      annual_revenue: Records.money(params["revenue"], params["currency"]),
      account_owner_id: if(params["mine"] == "true", do: socket.assigns.actor.subject)
    }

    case ContractCall.command(socket, "crm.add_company", input) do
      {:ok, receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, "Company added")
         |> push_navigate(to: ~p"/companies/#{receipt.identity.company_id}")}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :company))}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.restore_company", %{company_id: id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Company restored")
         |> load()
         |> preview(socket.assigns.preview_id)}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("destroy", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.destroy_company", %{company_id: id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Company deleted for good")
         |> load()
         |> preview(socket.assigns.preview_id)}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp blank_form,
    do:
      to_form(
        %{
          "name" => "",
          "domain" => "",
          "linkedin" => "",
          "revenue" => "",
          "currency" => "USD",
          "mine" => "true"
        },
        as: :company
      )

  defp path(params) do
    query = params |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
    if query == "", do: ~p"/companies", else: "/companies?" <> query
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} current={:companies} favorites={@favorites}>
      <:title icon="hero-building-office-2" count={@count}>
        {if(@trash, do: "Companies in the trash", else: "Companies")}
      </:title>
      <:actions>
        <.button
          :if={!@trash && ContractCall.can?(@actor, "crm.add_company")}
          id="add-company"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Add a company
        </.button>
      </:actions>
      <:toolbar>
        <.toolbar
          id="companies-toolbar"
          q={@q}
          trash={@trash}
          path={~p"/companies"}
          params={@params}
        />
      </:toolbar>

      <.form_panel :if={@adding} title="New company">
        <.form for={@form} id="company-form" phx-submit="add" class="grid gap-x-4 sm:grid-cols-2">
          <.input field={@form[:name]} label="Name" />
          <.input field={@form[:domain]} label="Domain" placeholder="airbnb.com" />
          <.input field={@form[:linkedin]} label="LinkedIn" />
          <div class="flex gap-2">
            <div class="flex-1">
              <.input field={@form[:revenue]} label="Annual revenue" inputmode="decimal" />
            </div>
            <div class="w-24">
              <.input field={@form[:currency]} label="Currency" maxlength="3" />
            </div>
          </div>
          <.input field={@form[:mine]} type="checkbox" label="I am its account owner" />
          <div class="flex gap-2 pt-2 sm:col-span-2">
            <.button id="company-form-submit" variant="primary">Add</.button>
            <.button type="button" phx-click="toggle_add">Cancel</.button>
          </div>
        </.form>
      </.form_panel>

      <.empty :if={@count == 0} id="companies-empty">
        {if(@trash, do: "The trash is empty.", else: "No companies match.")}
      </.empty>

      <div :if={@count > 0 || @previewed} class="flex flex-wrap items-start gap-4">
        <div :if={@count > 0} class="min-w-0 flex-[999_1_480px]">
          <.table
            :if={@count > 0}
            id="companies"
            rows={@streams.companies}
            sorting={%{sort: @sort, dir: @dir, path: ~p"/companies", params: @params}}
            row_click={fn {_id, c} -> JS.patch(path(Map.put(@params, "preview", c.company_id))) end}
          >
            <:col :let={{_id, company}} label="Name" sort="name">
              <.record_name name={Records.name(company.name, "Unnamed company")} />
            </:col>
            <:col :let={{_id, company}} label="Domain" sort="domain">
              <span class="text-fg-secondary">{Records.url(company.domain_name)}</span>
            </:col>
            <:col :let={{_id, company}} label="Annual revenue" num>
              {Records.money(company.annual_revenue)}
            </:col>
            <:col :let={{_id, company}} label="Account owner" sort="owner">
              <.member id={company.account_owner_id} />
            </:col>
            <:col :let={{_id, company}} label="Added" sort="added" num>
              {Records.day(company.added_at)}
            </:col>
            <:action :let={{_id, company}}>
              <.button
                :if={@trash && ContractCall.can?(@actor, "crm.restore_company")}
                id={"restore-#{company.company_id}"}
                phx-click="restore"
                phx-value-id={company.company_id}
                class="btn btn-sm"
              >
                Restore
              </.button>
              <.button
                :if={@trash && ContractCall.can?(@actor, "crm.destroy_company")}
                id={"destroy-#{company.company_id}"}
                phx-click="destroy"
                phx-value-id={company.company_id}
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
          id="company-preview"
          deleted={@previewed.company.deleted_at != nil}
          label="Company details"
          name={Records.name(@previewed.company.name, "Unnamed company")}
          open={~p"/companies/#{@previewed.company.company_id}"}
          close={path(@params)}
        >
          <:field icon="hero-globe-alt" label="Domain">
            {Records.url(@previewed.company.domain_name)}
          </:field>
          <:field icon="hero-link" label="LinkedIn">
            {Records.url(@previewed.company.linkedin_link)}
          </:field>
          <:field icon="hero-banknotes" label="Revenue">
            <span class="tabular-nums">{Records.money(@previewed.company.annual_revenue)}</span>
          </:field>
          <:field icon="hero-user-circle" label="Account owner">
            <.member id={@previewed.company.account_owner_id} />
          </:field>
          <:field icon="hero-calendar" label="Added">
            <span class="tabular-nums">{Records.day(@previewed.company.added_at)}</span>
          </:field>
          <:section :if={@previewed.people} label="People" count={length(@previewed.people)}>
            <p :if={@previewed.people == []} class="text-fg-tertiary">Nobody works here yet.</p>
            <div class="flex flex-wrap gap-1.5">
              <.link
                :for={person <- @previewed.people}
                navigate={~p"/people/#{person.person_id}"}
                class="inline-flex h-7 items-center gap-2 rounded-[6px] bg-surface-1 px-2 hover:bg-canvas"
              >
                <.initial label={Records.person_name(person)} shape={:round} />
                {Records.person_name(person)}
                <span :if={person.job_title} class="text-[12px] text-fg-tertiary">
                  {person.job_title}
                </span>
              </.link>
            </div>
          </:section>
          <:section
            :if={@previewed.opportunities}
            label="Opportunities"
            count={length(@previewed.opportunities)}
          >
            <p :if={@previewed.opportunities == []} class="text-fg-tertiary">
              No opportunities yet.
            </p>
            <.link
              :for={opportunity <- @previewed.opportunities}
              navigate={~p"/opportunities/#{opportunity.opportunity_id}"}
              class="grid grid-cols-[minmax(0,1fr)_auto] gap-x-3 gap-y-0.5 rounded-[8px] border border-line-faint px-3 py-2.5 hover:border-line-strong"
            >
              <span class="truncate font-medium">
                {Records.name(opportunity.name, "Unnamed opportunity")}
              </span>
              <span class="tabular-nums">{Records.money(opportunity.amount)}</span>
              <span class="text-[12px] tabular-nums text-fg-tertiary">
                {opportunity.close_date && "Close #{Records.day(opportunity.close_date)}"}
              </span>
              <.chip>{CrmWeb.Live.Labels.stage(opportunity.stage)}</.chip>
            </.link>
          </:section>
        </.preview>
      </div>
    </Layouts.crm>
    """
  end
end
