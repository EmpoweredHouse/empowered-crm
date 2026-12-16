defmodule CrmWeb.CompaniesLive do
  @moduledoc """
  The companies, as a table, board or calendar: searched by name and filtered by domain, sorted by a column, and the trash,
  from where a company is restored. A company is added here. A row opens the company in a panel
  beside the list (`?preview=<id>`), with its people and opportunities, each read for that
  company alone; opening or closing it leaves the list as it is, and the panel opens the
  company's own page.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  alias CrmWeb.ExplanationPanel
  alias CrmWeb.DirectoryComponents
  alias CrmWeb.Live.DirectoryList

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Companies",
       adding: socket.assigns.open_create?,
       form: blank_form()
     )}
  end

  @impl true
  def handle_params(_params, uri, socket), do: {:noreply, DirectoryList.open(socket, uri)}

  @doc false
  @spec preview(Phoenix.LiveView.Socket.t(), String.t() | nil) :: Phoenix.LiveView.Socket.t()
  def preview(socket, nil), do: assign(socket, preview_id: nil, previewed: nil, explanation: nil)

  def preview(socket, id) do
    company = ContractCall.row(socket, "crm.find_company", %{company_id: id})

    assign(socket,
      explanation: nil,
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
    CrmWeb.Live.DirectoryRecord.related(socket, query, %{company_id: id})
  end

  defp table_actions(%{controls: %{layout: "table", workspace: workspace}, trash: false} = a),
    do: ExplanationPanel.linked(a.actor, a.table_fields, workspace, :table)

  defp table_actions(_), do: []

  defp preview_scopes(%{controls: %{workspace: nil}}), do: [{"preview-direct", :detail}]

  defp preview_scopes(a) do
    for item <- ExplanationPanel.linked(a.actor, a.table_fields, a.controls.workspace, :detail),
        do: {"preview-" <> item.metric, item.scope}
  end

  @impl true
  def handle_event("explain", params, socket) do
    a = socket.assigns

    selection =
      with %{company_id: id} = row <- Enum.find(a.rows, &(&1.company_id == params["record"])),
           %{metric: metric, scope: {:table, view, revision, _} = scope} <-
             Enum.find(table_actions(a), &(&1.metric == params["metric"])),
           true <- params["view"] == view and params["revision"] == to_string(revision) do
        %{
          id: id,
          scope: scope,
          launch: make_ref(),
          cut: a.summary_cut,
          heading: Records.name(row.name, "Unnamed company"),
          return_to: "explain-#{id}-#{metric}"
        }
      else
        _ -> nil
      end

    {:noreply, assign(socket, explanation: selection)}
  end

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
         |> DirectoryList.reload()}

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
         |> DirectoryList.reload()}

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
          "currency" => "",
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
    assigns = assign(assigns, :table_actions, table_actions(assigns))

    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-building-office-2">
        {if(@trash, do: "Companies in the trash", else: "Companies")}
      </:title>
      <:actions>
        <DirectoryComponents.search
          :if={!@paused}
          id="companies-toolbar"
          controls={@controls}
          search_error={@search_error}
        />
        <.button
          :if={!@trash && @navigation.can_create?}
          id="add-company"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Add a company
        </.button>
      </:actions>
      <:toolbar>
        <DirectoryComponents.controls
          id="companies-toolbar"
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
          lookup_error={@lookup_error}
          choices={@choices}
          companies={@companies}
          lookup={@lookup}
          lookup_page={@lookup_page}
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
              <.input
                field={@form[:currency]}
                label="Currency for amount"
                placeholder="EUR"
                maxlength="3"
              />
            </div>
          </div>
          <.input field={@form[:mine]} type="checkbox" label="I am its account owner" />
          <div class="flex gap-2 pt-2 sm:col-span-2">
            <.button id="company-form-submit" variant="primary">Add</.button>
            <.button type="button" phx-click="toggle_add">Cancel</.button>
          </div>
        </.form>
      </.form_panel>

      <div :if={@preview_id && !@previewed} role="status">
        Company unavailable. <button class="btn btn-sm" phx-click="directory-retry">Retry</button>
        <.link patch={path(@params)} class="btn btn-sm">Close</.link>
      </div>
      <.empty :if={!@paused && @rows == []} id="companies-empty">
        {if(@trash, do: "The trash is empty.", else: "No companies match.")}
      </.empty>

      <div
        id="companies-results"
        tabindex="-1"
        phx-hook="DirectoryFocus"
        data-kind="company"
        data-selected={@previewed && @preview_id}
        data-focus={@return_focus}
        data-return={@record_links && @record_links.current.back}
        class={["flex flex-wrap", @controls.layout == "table" && "directory-table"]}
      >
        <div :if={!@paused} class="min-w-0 flex-[999_1_480px]">
          <.live_component
            :if={@explanation && @explanation.cut == @summary_cut}
            module={ExplanationPanel}
            id="table-calculations"
            session={@session}
            subject={@actor.subject}
            record={{:company, @explanation.id}}
            scope={@explanation.scope}
            heading={@explanation.heading}
            launch={@explanation.launch}
            return_to={@explanation.return_to}
          />
          <DirectoryComponents.results
            calendar={@calendar}
            selection={@selection}
            dimension={@table_group}
            directory_totals={@directory_totals}
            abv_totals={@abv_totals}
            qualifications={@qualifications}
            controls={@controls}
            companies={@companies}
            id="companies"
            rows={@rows}
            row_id={&"company-#{&1.company_id}"}
            sorting={%{sort: @controls.sort, dir: @controls.dir, event: "directory:header"}}
            row_click={fn c -> JS.patch(path(Map.put(@params, "preview", c.company_id))) end}
          >
            <:col :let={company} label="Name" sort="name">
              <.link
                id={"open-company-#{company.company_id}"}
                patch={path(Map.put(@params, "preview", company.company_id))}
                class="inline-flex rounded-sm hover:underline focus:outline-2 focus:outline-offset-2 focus:outline-current"
              >
                <.record_name name={Records.name(company.name, "Unnamed company")} />
              </.link>
            </:col>
            <:col :let={company} :if={"domain" in @controls.columns} label="Domain" sort="domain">
              <span class="text-fg-secondary">{Records.url(company.domain_name)}</span>
            </:col>
            <:col :let={company} :if={"revenue" in @controls.columns} label="Annual revenue" num>
              {Records.money(company.annual_revenue)}
            </:col>
            <:col :let={company} :if={"owner" in @controls.columns} label="Account owner" sort="owner">
              <.member id={company.account_owner_id} />
            </:col>
            <:col :let={company} :if={"added" in @controls.columns} label="Added" sort="added" num>
              {Records.day(company.added_at)}
            </:col>
            <:col
              :let={record}
              :for={
                key <- Enum.filter(~w(icp employee_count industry_id), &(&1 in @controls.columns))
              }
              label={CrmWeb.DirectoryControls.label(key)}
            >
              {@qualifications[record.company_id][key]}
            </:col>
            <:col :let={company} :if={@main_contacts} label="Main contact">
              {@main_contacts[company.company_id]}
            </:col>
            <:col :let={record} :for={field <- @table_fields} label={field.name}>
              <span class="text-fg-secondary">{Map.get(
                @value_cells,
                {field.field_id, record.company_id},
                "Unavailable"
              )}</span>
            </:col>
            <:action :let={company} :if={@table_actions != []}>
              <button
                :for={item <- @table_actions}
                id={"explain-#{company.company_id}-#{item.metric}"}
                type="button"
                class="btn btn-sm"
                aria-label={"Explain #{item.name} for #{Records.name(company.name, "Unnamed company")}"}
                phx-click="explain"
                phx-value-record={company.company_id}
                phx-value-metric={item.metric}
                phx-value-view={@controls.workspace.workspace_view_id}
                phx-value-revision={@controls.workspace.revision}
              >Explain {item.name}</button>
            </:action>
            <:action :let={company} :if={@trash}>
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
          </DirectoryComponents.results>
        </div>
        <.preview
          :if={@previewed}
          id="company-preview"
          deleted={@previewed.company.deleted_at != nil}
          label="Company details"
          name={Records.name(@previewed.company.name, "Unnamed company")}
          links={@record_links}
          base={@base}
          open={
            if @record_links,
              do: @record_links.current.detail,
              else: ~p"/companies/#{@previewed.company.company_id}"
          }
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
          <:calculation :if={
            @previewed.people == :unavailable || @previewed.opportunities == :unavailable
          }>
            <p role="status">
              Related records unavailable.
              <button class="btn btn-sm" phx-click="directory-retry">Retry</button>
            </p>
          </:calculation>
          <:calculation :if={!@trash && is_nil(@previewed.company.deleted_at)}>
            <.live_component
              :for={{id, scope} <- preview_scopes(assigns)}
              module={ExplanationPanel}
              id={id}
              session={@session}
              subject={@actor.subject}
              record={{:company, @previewed.company.company_id}}
              scope={scope}
            />
          </:calculation>
          <:section :if={is_list(@previewed.people)} label="People" count={length(@previewed.people)}>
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
            :if={is_list(@previewed.opportunities)}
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
