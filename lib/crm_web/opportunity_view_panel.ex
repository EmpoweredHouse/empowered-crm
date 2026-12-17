defmodule CrmWeb.OpportunityViewPanel do
  @moduledoc "Signed-in table context and editor for reusable opportunity filters."
  use CrmWeb, :html
  alias Crm.{OpportunityViews, ReadModels}
  alias Crm.OpportunityViews.Definition
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Labels
  @salt "saved opportunity editor"
  @list "crm.list_opportunity_views"
  @resolve "crm.resolve_opportunity_view"
  @save "crm.save_opportunity_view"
  @revise "crm.revise_opportunity_view"

  @spec load(Phoenix.LiveView.Socket.t()) :: {map(), list()}
  def load(socket) do
    a = socket.assigns
    id = unless a.trash, do: a.params["view"]

    with {:ok, actor} <- ContractCall.actor(socket),
         true <- actor.subject == a.actor.subject do
      ReadModels.consistent(fn -> table(actor, a, id) end)
    else
      _ -> {%{status: :unavailable}, []}
    end
  end

  defp table(actor, a, nil) do
    rows =
      ContractCall.rows(actor, "crm.list_opportunities", %{
        in_trash: a.trash,
        stage: a.stage,
        company_id: a.company
      })

    if a.trash or not OpportunityViews.allowed?(actor, @list) do
      {%{status: :hidden}, rows}
    else
      {panel(actor, a, nil, nil), rows}
    end
  end

  defp table(actor, a, id) do
    with true <- OpportunityViews.allowed?(actor, @list),
         {:ok, %{} = snapshot} <- ContractCall.query(actor, @resolve, %{opportunity_view_id: id}),
         %{} = view <- OpportunityViews.current(actor, id),
         {:ok, rows} <- ContractCall.query(actor, "crm.list_opportunities", %{}) do
      ids = MapSet.new(snapshot.opportunity_ids)

      {panel(actor, a, view, snapshot),
       Enum.filter(rows, &MapSet.member?(ids, &1.opportunity_id))}
    else
      _ -> {%{status: :unavailable}, []}
    end
  end

  defp panel(actor, a, view, snapshot) do
    page = page(a.params["views"])

    with true <- OpportunityViews.ready?(),
         {:ok, views} <- ContractCall.query(actor, @list, %{page: page, page_size: 8}) do
      filters =
        if view,
          do: Jason.decode!(view.definition),
          else: %{
            "stages" => if(a.stage, do: [to_string(a.stage)], else: []),
            "company_id" => a.company
          }

      target = if view, do: {view.opportunity_view_id, view.revision}

      editable =
        if view,
          do: view.author_id == actor.subject and OpportunityViews.allowed?(actor, @revise),
          else: OpportunityViews.allowed?(actor, @save)

      key = Ecto.UUID.generate()

      companies =
        if OpportunityViews.companies?(actor),
          do: ContractCall.rows(actor, "crm.list_companies"),
          else: []

      %{
        status: :ready,
        views: views,
        view: view,
        snapshot: snapshot,
        filters: filters,
        shared: view && view.shared,
        page: page,
        editing: false,
        editable: editable and OpportunityViews.allowed?(actor, @resolve),
        companies: Map.new(companies, &{&1.company_id, &1.name}),
        token: Phoenix.Token.encrypt(CrmWeb.Endpoint, @salt, {actor.subject, target, key})
      }
    else
      _ -> %{status: :unavailable}
    end
  end

  defp page(value) when is_binary(value) do
    case Integer.parse(value) do
      {p, ""} when p > 0 -> p
      _ -> 1
    end
  end

  defp page(_), do: 1

  @spec recover(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def recover(socket, params) do
    panel = socket.assigns.view_panel

    with {:ok, _, _, _, stages} <- editor(socket, params),
         true <- Enum.all?(stages, &Labels.parse(:opportunity_stage, &1)),
         company = params["company"],
         true <- company in [nil, ""] or Map.has_key?(panel.companies, company) do
      filters = %{"stages" => stages, "company_id" => company}

      draft = %{
        panel
        | editing: true,
          token: params["editor"],
          filters: filters,
          shared: params["shared"] == "true"
      }

      assign(socket, view_panel: draft, pending_view: nil)
    else
      :error when panel.status != :unavailable ->
        assign(socket, :pending_view, nil)

      _ ->
        assign(socket,
          view_panel: %{status: :unavailable},
          pending_view: Map.take(params, ~w(editor stages company shared))
        )
    end
  end

  defp editor(socket, p) do
    subject = socket.assigns.actor.subject

    with %{status: :ready, editable: true, view: view} <- socket.assigns.view_panel,
         {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket),
         token when is_binary(token) <- p["editor"],
         {:ok, {^subject, target, key}} <-
           Phoenix.Token.decrypt(socket, @salt, token, max_age: :infinity),
         true <- same_view?(view, target),
         stages when is_list(stages) <- p["stages"] || [],
         true <- Enum.all?(stages, &is_binary/1),
         true <- is_nil(p["company"]) or is_binary(p["company"]) do
      {:ok, actor, target, key, stages}
    else
      _ -> :error
    end
  end

  defp same_view?(nil, nil), do: true
  defp same_view?(%{opportunity_view_id: id}, {id, _revision}), do: true
  defp same_view?(_, _), do: false

  @spec submit(Phoenix.LiveView.Socket.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def submit(socket, p) do
    with {:ok, actor, target, key, stages} <- editor(socket, p),
         json = Definition.encode(stages, p["company"]),
         {name, input} =
           command(target, %{"definition" => json, "shared" => p["shared"] == "true"}),
         true <-
           OpportunityViews.access?(actor, name, input) and
             OpportunityViews.allowed?(actor, @list) and
             OpportunityViews.allowed?(actor, @resolve),
         {:ok, receipt} <- ContractCall.command(actor, name, input, key),
         true <-
           not receipt.duplicate or
             OpportunityViews.matches?(actor, receipt.command_id, name, input),
         id = receipt.identity.opportunity_view_id,
         {:ok, %{}} <- ContractCall.query(socket, @resolve, %{opportunity_view_id: id}) do
      {:ok, id}
    else
      {:error, message} when is_binary(message) ->
        {:error, message}

      _ ->
        {:error, "Unable to verify this view. Retry unchanged or refresh to discard your draft."}
    end
  end

  defp command(nil, input), do: {@save, input}

  defp command({id, n}, input),
    do: {@revise, Map.merge(input, %{"opportunity_view_id" => id, "expected_revision" => n})}

  defp description(view, companies) do
    f = Jason.decode!(view.definition)
    stages = Enum.map_join(f["stages"], ", ", &String.capitalize/1)

    if f["company_id"],
      do: stages <> " · " <> (companies[f["company_id"]] || "Selected company"),
      else: stages
  end

  attr :panel, :map, required: true

  def saved(assigns) do
    ~H"""
    <section
      :if={@panel.status == :unavailable}
      id="view-unavailable"
      role="alert"
      class="rounded-lg border border-line-faint p-4"
    >
      <%!-- LiveView needs a matching form to deliver the old draft during rejoin. --%>
      <form id="view-form" phx-change="draft-view" hidden></form>
      This view is unavailable. Check your access or try again.
      <button class="btn btn-sm" phx-click="refresh-view">Retry</button>
      <.link patch={~p"/opportunities"} class="btn btn-sm">All opportunities</.link>
    </section>
    <section
      :if={@panel.status == :ready}
      id="saved-views"
      aria-label="Saved opportunity views"
      class="min-w-0 rounded-lg border border-line-faint bg-surface-1 p-3 text-sm"
    >
      <div :if={@panel.view} id="active-view" class="mb-3 flex flex-wrap items-center gap-2">
        <strong>{@panel.view.label} · Revision {@panel.view.revision}</strong>
        <span>{description(@panel.view, @panel.companies)}</span>
        <span>{if @panel.view.shared, do: "Shared", else: "Private"}</span>
        <span class="text-fg-secondary">Checked {Calendar.strftime(
          @panel.snapshot.resolved_at,
          "%H:%M:%S UTC"
        )}</span>
        <button id="refresh-view" class="btn btn-sm" phx-click="refresh-view">Refresh</button>
        <.link patch={~p"/opportunities"} class="btn btn-sm">All opportunities</.link>
      </div>
      <details id="view-picker" open={@panel.page > 1}>
        <summary class="cursor-pointer font-medium">Saved views</summary>
        <p :if={@panel.views == []} class="py-2">No saved views on this page.</p>
        <div class="grid gap-2 py-2 sm:grid-cols-2">
          <.link
            :for={v <- @panel.views}
            patch={~p"/opportunities?#{[view: v.opportunity_view_id]}"}
            class="rounded-md bg-surface-3 p-2 hover:underline"
          >
            <strong>{v.label}</strong>
            · {if v.shared, do: "Shared", else: "Private"} · {description(v, @panel.companies)}
          </.link>
        </div>
        <.link
          :if={@panel.page > 1}
          patch={~p"/opportunities?#{[views: @panel.page - 1]}"}
          class="btn btn-sm"
        >Previous views</.link>
        <.link
          :if={length(@panel.views) == 8}
          patch={~p"/opportunities?#{[views: @panel.page + 1]}"}
          class="btn btn-sm"
        >Next views</.link>
      </details>
      <details :if={@panel.editable} id="view-editor" open={@panel.editing} class="mt-2">
        <summary class="cursor-pointer font-medium">
          {if @panel.view, do: "Edit view", else: "Save a view"}
        </summary>
        <form id="view-form" phx-change="draft-view" phx-submit="save-view" class="mt-3 grid gap-3">
          <input type="hidden" name="editor" value={@panel.token} />
          <fieldset>
            <legend class="mb-2">Choose one or more stages</legend>
            <div class="flex flex-wrap gap-3">
              <label
                :for={{label, stage} <- Labels.options(:opportunity_stage)}
                class="flex items-center gap-2"
              >
                <input
                  type="checkbox"
                  class="checkbox checkbox-sm"
                  name="stages[]"
                  value={stage}
                  checked={stage in @panel.filters["stages"]}
                />{label}
              </label>
            </div>
          </fieldset>
          <label :if={map_size(@panel.companies) > 0} class="grid gap-1">
            Company
            <select name="company" class="select w-full max-w-sm">
              <option value="">Every company</option>
              <option
                :for={{id, name} <- Enum.sort_by(@panel.companies, &elem(&1, 1))}
                value={id}
                selected={id == @panel.filters["company_id"]}
              >
                {name || "Unnamed company"}
              </option>
            </select>
          </label>
          <label class="flex items-center gap-2">
            <input
              type="checkbox"
              class="checkbox checkbox-sm"
              name="shared"
              value="true"
              checked={@panel.shared}
            />Share with workspace
          </label>
          <p class="text-fg-secondary">
            Private unless shared. Search and sorting stay local. Sharing gives no additional record access.
          </p>
          <button type="submit" class="btn btn-primary justify-self-start">{if @panel.view,
            do: "Save changes",
            else: "Save view"}</button>
        </form>
      </details>
    </section>
    """
  end
end
