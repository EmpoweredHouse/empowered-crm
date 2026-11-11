defmodule CrmWeb.CompaniesLive do
  @moduledoc """
  The companies, as a table: searched by name and domain, sorted by a column, and the trash,
  from where a company is restored. A company is added here, and opened on its own page.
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
    {:noreply,
     socket
     |> assign(:trash, params["trash"] == "true")
     |> assign(:q, params["q"] || "")
     |> assign(:sort, if(params["sort"] in @sorts, do: params["sort"], else: "name"))
     |> assign(:dir, if(params["dir"] == "desc", do: "desc", else: "asc"))
     |> assign(:params, Map.take(params, ~w(q sort dir trash)))
     |> load()}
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
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Company restored") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("destroy", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.destroy_company", %{company_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Company deleted for good") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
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

      <.table
        :if={@count > 0}
        id="companies"
        rows={@streams.companies}
        sorting={%{sort: @sort, dir: @dir, path: ~p"/companies", params: @params}}
        row_click={fn {_id, c} -> JS.navigate(~p"/companies/#{c.company_id}") end}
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
    </Layouts.crm>
    """
  end
end
