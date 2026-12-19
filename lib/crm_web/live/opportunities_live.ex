defmodule CrmWeb.OpportunitiesLive do
  @moduledoc """
  The opportunities, as a table: searched by name, filtered by stage and company, sorted by a
  column, and the trash, from where one is restored. An opportunity is created here, and opened
  on its own page; `CrmWeb.OpportunityBoardLive` shows the same ones by stage.
  """

  use CrmWeb, :live_view

  alias CrmWeb.{ContractCall, FollowUp, FollowUpPanel}
  alias CrmWeb.Live.{Labels, Records}

  @editor_salt "opportunity form editor"
  @sorts ~w(name amount stage close company added)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Opportunities")
     |> assign(:adding, socket.assigns.open_create?)
     |> assign(:form, blank_form())
     |> assign_choices()
     |> stream_configure(:opportunities, dom_id: &"opportunity-#{&1.opportunity_id}")}
  end

  @doc false
  def assign_choices(socket) do
    companies = ContractCall.rows(socket, "crm.list_companies")
    people = ContractCall.rows(socket, "crm.list_people")

    socket
    |> assign(:companies, Map.new(companies, &{&1.company_id, &1.name}))
    |> assign(:people, Map.new(people, &{&1.person_id, Records.person_name(&1)}))
    |> assign(:company_options, CrmWeb.PeopleLive.company_options(companies))
    |> assign(
      :person_options,
      [{"Nobody", ""} | for(p <- people, do: {Records.person_name(p), p.person_id})]
    )
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:pending_view, nil)
     |> assign(:trash, params["trash"] == "true")
     |> assign(:q, params["q"] || "")
     |> assign(:stage, Labels.parse(:opportunity_stage, params["stage"]))
     |> assign(:company, Records.blank(params["company"]))
     |> assign(:sort, if(params["sort"] in @sorts, do: params["sort"], else: "name"))
     |> assign(:dir, if(params["dir"] == "desc", do: "desc", else: "asc"))
     |> assign(:params, Map.take(params, ~w(q sort dir trash stage company view views)))
     |> load()}
  end

  defp load(socket) do
    %{q: q, sort: sort, dir: dir, trash: trash} = socket.assigns

    socket =
      if not trash and is_binary(socket.assigns.params["view"]),
        do: assign_choices(socket),
        else: socket

    {panel, deals} = CrmWeb.OpportunityViewPanel.load(socket)

    rows =
      deals
      |> Records.search(q, &[&1.name, socket.assigns.companies[&1.company_id]])
      |> Records.sort(key(sort, socket.assigns.companies), dir)

    calculations =
      not trash and CrmWeb.ExplanationPanel.opportunity_preview?(socket.assigns.actor)

    previews =
      if not trash and (calculations or FollowUp.visible?(socket.assigns.actor)),
        do: MapSet.new(rows, & &1.opportunity_id),
        else: MapSet.new()

    socket
    |> assign(
      view_panel: panel,
      count: length(rows),
      previews: previews,
      calculations: calculations,
      preview: nil
    )
    |> stream(:opportunities, rows, reset: true)
  end

  defp preview_label(false, _), do: "follow-up"

  defp preview_label(true, actor),
    do: if(FollowUp.visible?(actor), do: "calculations and follow-up", else: "calculations")

  defp key("name", _), do: & &1.name
  defp key("amount", _), do: &Records.get(&1.amount, :amount_micros)

  defp key("stage", _) do
    stages = Enum.map(Labels.choices(:opportunity_stage), &elem(&1, 0))
    &Enum.find_index(stages, fn stage -> stage == &1.stage end)
  end

  defp key("close", _), do: & &1.close_date
  defp key("company", companies), do: &companies[&1.company_id]
  defp key("added", _), do: & &1.added_at

  @impl true
  def handle_event("preview", %{"id" => id}, socket) do
    a = socket.assigns

    preview =
      with true <- MapSet.member?(a.previews, id),
           {:ok, actor} when actor == a.actor <- ContractCall.actor(socket),
           calculations = CrmWeb.ExplanationPanel.opportunity_preview?(actor),
           true <- calculations or FollowUp.visible?(actor),
           %{deleted_at: nil} = row <-
             ContractCall.row(actor, "crm.find_opportunity", %{opportunity_id: id}) do
        %{
          id: id,
          name: Records.name(row.name, "Unnamed opportunity"),
          calculations: calculations,
          follow_up: FollowUpPanel.preview(actor, id, a.preview)
        }
      else
        _ -> nil
      end

    {:noreply, assign(socket, preview: preview)}
  end

  def handle_event(event, params, socket)
      when event in ~w(create-follow-up retry-follow-up recover-follow-up),
      do: {:noreply, FollowUpPanel.handle(event, params, socket)}

  def handle_event("dismiss-preview", _, socket), do: {:noreply, assign(socket, preview: nil)}

  def handle_event("refresh-view", _, %{assigns: %{pending_view: nil}} = socket),
    do: {:noreply, load(socket)}

  def handle_event("refresh-view", _, socket),
    do: {:noreply, CrmWeb.OpportunityViewPanel.recover(load(socket), socket.assigns.pending_view)}

  def handle_event("draft-view", params, socket),
    do: {:noreply, CrmWeb.OpportunityViewPanel.recover(socket, params)}

  def handle_event("save-view", params, socket) do
    case CrmWeb.OpportunityViewPanel.submit(socket, params) do
      {:ok, id} ->
        {:noreply, push_patch(socket, to: path(%{"view" => id}))}

      {:error, message} ->
        {:noreply,
         socket
         |> load()
         |> CrmWeb.OpportunityViewPanel.recover(params)
         |> put_flash(:error, message)}
    end
  end

  def handle_event("search", %{"q" => q}, socket),
    do: patch_filters(socket, Map.put(socket.assigns.params, "q", q))

  def handle_event("filter", params, socket) do
    params =
      Map.merge(socket.assigns.params, Map.take(params, ["stage", "company"]))

    patch_filters(socket, params)
  end

  def handle_event("toggle_add", _params, socket),
    do: {:noreply, assign(socket, adding: !socket.assigns.adding, form: blank_form())}

  def handle_event("add", event, socket) do
    case create(socket, event) do
      {:ok, receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, "Opportunity created")
         |> push_navigate(to: ~p"/opportunities/#{receipt.identity.opportunity_id}")}

      {:error, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.restore_opportunity", %{opportunity_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Opportunity restored") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("destroy", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.destroy_opportunity", %{opportunity_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Opportunity deleted for good") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  @doc "Checks the original editor against both the mounted page and the current grant."
  @spec editor(Phoenix.LiveView.Socket.t(), map()) ::
          {:ok, EhosContract.Actor.t(), String.t()} | {:error, Phoenix.LiveView.Socket.t()}
  def editor(socket, event) do
    subject = socket.assigns.actor.subject

    with {:ok, actor} <- ContractCall.actor(socket),
         true <- actor.subject == subject and socket.assigns.navigation.can_create?,
         true <- ContractCall.can?(actor, "crm.create_opportunity"),
         token when is_binary(token) <- event["editor"],
         {:ok, {^subject, key}} <-
           Phoenix.Token.decrypt(socket, @editor_salt, token, max_age: :infinity) do
      if socket.assigns.adding and socket.assigns.form.params["submission"] != key,
        do: {:error, socket},
        else: {:ok, actor, key}
    else
      {:error, reason} when reason in [:ehos_unavailable, :renewal_busy] ->
        {:error,
         put_flash(socket, :error, ContractCall.message("crm.create_opportunity", reason))}

      _ ->
        {:error,
         socket
         |> assign(adding: false, form: blank_form())
         |> put_flash(:error, "This opportunity form is no longer available.")}
    end
  end

  @doc "Creates an opportunity as the editor checked for this submission."
  @spec create(Phoenix.LiveView.Socket.t(), map()) ::
          {:ok, EhosContract.Receipt.t()} | {:error, Phoenix.LiveView.Socket.t()}
  def create(socket, %{"opportunity" => params} = event) do
    with {:ok, actor, key} <- editor(socket, event) do
      submit(socket, actor, params, key)
    end
  end

  defp submit(socket, actor, params, key) do
    fields = input(params, actor)

    case ContractCall.command(actor, "crm.create_opportunity", fields, key) do
      {:ok, %{duplicate: true, events: [created]} = receipt} ->
        retry_result(socket, receipt, created, fields, params, key)

      {:ok, receipt} ->
        {:ok, receipt}

      {:error, message} ->
        {:error, socket |> put_flash(:error, message) |> assign(:form, draft_form(params, key))}
    end
  end

  # The first receipt belongs to the form even when its recovered fields changed.
  defp retry_result(socket, receipt, created, fields, params, key) do
    original = Map.take(created, Map.keys(fields))
    submitted = %{fields | stage: fields.stage || :new}

    if ContractCall.encode(original) == ContractCall.encode(submitted) do
      {:ok, receipt}
    else
      message =
        "Opportunity already created. Changes were not saved. Copy them before closing this form."

      {:error,
       socket |> assign(adding: true, form: draft_form(params, key)) |> put_flash(:error, message)}
    end
  end

  @doc false
  @spec draft_form(map(), String.t()) :: Phoenix.HTML.Form.t()
  def draft_form(params, key), do: to_form(Map.put(params, "submission", key), as: :opportunity)

  defp input(params, actor) do
    %{
      name: Records.blank(params["name"]),
      amount: Records.money(params["amount"], params["currency"]),
      close_date: Records.date(params["close_date"]),
      stage: Labels.parse(:opportunity_stage, params["stage"]),
      company_id: Records.blank(params["company_id"]),
      point_of_contact_id: Records.blank(params["point_of_contact_id"]),
      owner_id: if(params["mine"] == "true", do: actor.subject)
    }
  end

  @doc false
  def blank_form(stage \\ "new"),
    do:
      to_form(
        %{
          "submission" => Ecto.UUID.generate(),
          "name" => "",
          "amount" => "",
          "currency" => "",
          "close_date" => "",
          "stage" => stage,
          "company_id" => "",
          "point_of_contact_id" => "",
          "mine" => "true"
        },
        as: :opportunity
      )

  # Replaying unchanged toolbar forms after the editor must not reset its key.
  defp patch_filters(socket, params) do
    to = path(params)

    if to == path(socket.assigns.params),
      do: {:noreply, socket},
      else: {:noreply, push_patch(socket, to: to)}
  end

  defp path(params) do
    query = params |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
    if query == "", do: ~p"/opportunities", else: "/opportunities?" <> query
  end

  defp editor_marker(subject, key),
    do: Phoenix.Token.encrypt(CrmWeb.Endpoint, @editor_salt, {subject, key})

  @doc "The form that creates an opportunity, here and on the board."
  attr :form, :any, required: true
  attr :company_options, :list, required: true
  attr :person_options, :list, required: true

  attr :editor, :string, required: true
  attr :change, :string, default: nil

  def opportunity_form(assigns) do
    ~H"""
    <.form_panel title="New opportunity">
      <.form
        for={@form}
        id="opportunity-form"
        phx-change={@change}
        phx-submit="add"
        class="grid gap-x-4 sm:grid-cols-2"
      >
        <input
          type="hidden"
          name="editor"
          value={editor_marker(@editor, @form.params["submission"])}
        />
        <.input field={@form[:name]} label="Name" />
        <.input
          field={@form[:stage]}
          type="select"
          label="Stage"
          options={Labels.options(:opportunity_stage)}
        />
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
        <.input field={@form[:close_date]} type="date" label="Close date" />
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
        <.input field={@form[:mine]} type="checkbox" label="I own it" />
        <div class="flex gap-2 pt-2 sm:col-span-2">
          <.button id="opportunity-form-submit" variant="primary">Create</.button>
          <.button type="button" phx-click="toggle_add">Cancel</.button>
        </div>
      </.form>
    </.form_panel>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-currency-dollar" count={if @view_panel.status != :unavailable, do: @count}>
        {if(@trash, do: "Opportunities in the trash", else: "Opportunities")}
      </:title>
      <:actions>
        <.view_switch label="View">
          <:option path={~p"/opportunities"} on>Table</:option>
          <:option id="to-board" path={~p"/opportunities/board"}>By stage</:option>
        </.view_switch>
        <.button
          :if={!@trash && @navigation.can_create?}
          id="add-opportunity"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Create an opportunity
        </.button>
      </:actions>
      <:toolbar>
        <.toolbar
          id="opportunities-toolbar"
          q={@q}
          trash={@trash}
          path={~p"/opportunities"}
          params={@params}
        >
          <.form
            :if={@trash || !@params["view"]}
            for={%{}}
            id="opportunities-filter"
            phx-change="filter"
            class="flex min-w-0 flex-wrap gap-2"
          >
            <.input
              type="select"
              name="stage"
              value={@stage && Atom.to_string(@stage)}
              options={[{"Every stage", ""} | Labels.options(:opportunity_stage)]}
              class="select select-sm h-9"
            />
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

      <CrmWeb.OpportunityViewPanel.saved panel={@view_panel} pending={@pending_view} />
      <.opportunity_form
        :if={@adding}
        editor={@actor.subject}
        form={@form}
        company_options={@company_options}
        person_options={@person_options}
      />

      <.empty :if={@count == 0 and @view_panel.status != :unavailable} id="opportunities-empty">
        {if(@trash, do: "The trash is empty.", else: "No opportunities match.")}
      </.empty>

      <aside
        :if={@preview}
        aria-label={
          if @preview.calculations, do: "Opportunity calculation preview", else: "Opportunity preview"
        }
        phx-remove={JS.focus(to: "#preview-#{@preview.id}")}
        class="min-w-0 rounded-lg border p-3"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h2
            tabindex="-1"
            id="preview-heading"
            phx-mounted={JS.focus()}
            class="font-semibold break-all"
          >
            {@preview.name}
          </h2>
          <button
            type="button"
            class="btn btn-sm"
            id="dismiss-preview"
            phx-click="dismiss-preview"
          >Close preview</button>
        </div>
        <.live_component
          :if={@preview.calculations}
          module={CrmWeb.ExplanationPanel}
          id="opportunity-preview"
          preview={true}
          session={@session}
          subject={@actor.subject}
          record={{:opportunity, @preview.id}}
          scope={:detail}
        />
        <FollowUpPanel.panel
          :if={@preview.follow_up}
          panel={@preview.follow_up}
          name={@preview.name}
          actor={@actor}
        />
      </aside>

      <.table
        :if={@count > 0}
        id="opportunities"
        rows={@streams.opportunities}
        sorting={%{sort: @sort, dir: @dir, path: ~p"/opportunities", params: @params}}
        row_click={fn {_id, o} -> JS.navigate(~p"/opportunities/#{o.opportunity_id}") end}
      >
        <:col :let={{_id, o}} label="Name" sort="name">
          <.record_name name={Records.name(o.name, "Unnamed opportunity")} />
        </:col>
        <:col :let={{_id, o}} label="Amount" sort="amount" num>{Records.money(o.amount)}</:col>
        <:col :let={{_id, o}} label="Stage" sort="stage">
          <.chip>{Labels.stage(o.stage)}</.chip>
        </:col>
        <:col :let={{_id, o}} label="Close date" sort="close" num>
          {Records.day(o.close_date)}
        </:col>
        <:col :let={{_id, o}} label="Company" sort="company">
          <span :if={@companies[o.company_id]} class="inline-flex items-center gap-1.5">
            <.initial label={@companies[o.company_id]} />{@companies[o.company_id]}
          </span>
        </:col>
        <:col :let={{_id, o}} label="Point of contact">
          <span :if={@people[o.point_of_contact_id]} class="inline-flex items-center gap-1.5">
            <.initial label={@people[o.point_of_contact_id]} shape={:round} />
            {@people[o.point_of_contact_id]}
          </span>
        </:col>
        <:action :let={{_id, o}}>
          <button
            :if={MapSet.member?(@previews, o.opportunity_id)}
            type="button"
            id={"preview-#{o.opportunity_id}"}
            class="btn btn-sm scroll-mx-3"
            phx-hook=".PreviewFocus"
            phx-click="preview"
            phx-value-id={o.opportunity_id}
            aria-label={"Preview #{preview_label(@calculations, @actor)} for #{Records.name(o.name, "Unnamed opportunity")}"}
          >Preview {preview_label(@calculations, @actor)}</button>
          <.button
            :if={@trash && ContractCall.can?(@actor, "crm.restore_opportunity")}
            id={"restore-#{o.opportunity_id}"}
            phx-click="restore"
            phx-value-id={o.opportunity_id}
            class="btn btn-sm"
          >
            Restore
          </.button>
          <.button
            :if={@trash && ContractCall.can?(@actor, "crm.destroy_opportunity")}
            id={"destroy-#{o.opportunity_id}"}
            phx-click="destroy"
            phx-value-id={o.opportunity_id}
            data-confirm="Delete this for good? It cannot be restored."
            class="btn btn-sm btn-error btn-soft"
          >
            Delete for good
          </.button>
        </:action>
      </.table>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".PreviewFocus">
        export default {
          mounted() {
            // Tab can leave only the edge of the button inside the table viewport.
            this.el.addEventListener("focus", () => {
              if (this.el.matches(":focus-visible")) {
                this.el.scrollIntoView({block: "nearest", inline: "nearest"})
              }
            })
          }
        }
      </script>
    </Layouts.crm>
    """
  end
end
