defmodule CrmWeb.OpportunityViewPanel do
  @moduledoc "Signed-in table context and editor for reusable opportunity filters."
  use CrmWeb, :html
  alias Crm.{OpportunityViews, ReadModels}
  alias Crm.OpportunityViews.Definition
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Labels
  @salt "saved opportunity editor"
  @recovery_salt "saved opportunity draft"
  @fields ~w(editor stages company shared)
  @metadata ~w(_target _unused_editor _unused_company _unused_stages _unused_shared _unused_recovery)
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

    if a.trash or not OpportunityViews.allowed?(actor, @list) or
         not OpportunityViews.allowed?(actor, @resolve) do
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

    with true <- OpportunityViews.list_ready?(actor),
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
        editable: editable,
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
    with {:ok, draft} <- unpack(socket, Map.drop(params, @metadata)),
         {:ok, actor, target, _key, stages} <- editor(socket, draft) do
      restore(socket, actor, target, stages, draft, params["recovery"])
    else
      _ -> assign(socket, :pending_view, nil)
    end
  end

  defp unpack(socket, %{"recovery" => token} = params)
       when map_size(params) == 1 and is_binary(token) and byte_size(token) <= 8192,
       do: Phoenix.Token.decrypt(socket, @recovery_salt, token, max_age: :infinity)

  defp unpack(_, %{"recovery" => _}), do: :error
  defp unpack(_, params), do: {:ok, params}

  defp restore(socket, actor, target, stages, draft, recovery) do
    panel = socket.assigns.view_panel
    company = draft["company"]

    cond do
      panel.status == :unavailable ->
        pending(socket, draft, recovery)

      not editable?(panel, actor, target) ->
        assign(socket, :pending_view, nil)

      not company_available?(panel, actor, company) ->
        pending(socket, draft, recovery)

      true ->
        filters = %{"stages" => stages, "company_id" => company}

        updated = %{
          panel
          | editing: true,
            token: draft["editor"],
            filters: filters,
            shared: draft["shared"] == "true"
        }

        assign(socket, view_panel: updated, pending_view: nil)
    end
  end

  defp pending(socket, draft, recovery) do
    token = recovery || Phoenix.Token.encrypt(socket, @recovery_salt, draft)
    assign(socket, view_panel: %{status: :unavailable}, pending_view: %{"recovery" => token})
  end

  defp editor(socket, p) do
    subject = socket.assigns.actor.subject
    id = socket.assigns.params["view"]

    with true <- is_map(p),
         false <- socket.assigns.trash,
         true <- Enum.all?(Map.keys(p), &(&1 in @fields)),
         token when is_binary(token) and byte_size(token) <= 2048 <- p["editor"],
         {:ok, {^subject, target, key}} <-
           Phoenix.Token.decrypt(socket, @salt, token, max_age: :infinity),
         true <- same_view?(id, target),
         stages when is_list(stages) <- Map.get(p, "stages", []),
         true <- length(stages) <= length(Labels.choices(:opportunity_stage)),
         true <- Enum.all?(stages, &Labels.parse(:opportunity_stage, &1)),
         true <- Enum.uniq(stages) == stages,
         true <- valid_company?(p["company"]),
         true <- p["shared"] in [nil, "true", "false"],
         {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket) do
      {:ok, actor, target, key, stages}
    else
      _ -> :error
    end
  end

  defp valid_company?(value) when value in [nil, ""], do: true

  defp valid_company?(id),
    do: is_binary(id) and byte_size(id) == 36 and Ecto.UUID.cast(id) == {:ok, id}

  defp same_view?(nil, nil), do: true
  defp same_view?(id, {id, _revision}) when is_binary(id), do: true
  defp same_view?(_, _), do: false

  defp editable?(%{status: :ready, editable: true, view: view}, actor, target) do
    OpportunityViews.allowed?(actor, @list) and OpportunityViews.allowed?(actor, @resolve) and
      editable_target?(view, actor, target)
  end

  defp editable?(_, _, _), do: false

  defp editable_target?(nil, actor, nil), do: OpportunityViews.allowed?(actor, @save)

  defp editable_target?(%{opportunity_view_id: id}, %{subject: subject} = actor, {id, _}) do
    OpportunityViews.allowed?(actor, @revise) and
      match?(%{author_id: ^subject}, OpportunityViews.current(actor, id))
  end

  defp editable_target?(_, _, _), do: false

  defp company_available?(_, _, company) when company in [nil, ""], do: true

  defp company_available?(panel, actor, company) do
    Map.has_key?(panel.companies, company) and OpportunityViews.companies?(actor) and
      match?(
        %{deleted_at: nil},
        ContractCall.row(actor, "crm.find_company", %{company_id: company})
      )
  end

  @spec submit(Phoenix.LiveView.Socket.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def submit(socket, p) do
    panel = socket.assigns.view_panel

    with {:ok, actor, target, key, stages} <- editor(socket, Map.drop(p, @metadata)),
         true <- editable?(panel, actor, target),
         true <- company_available?(panel, actor, p["company"]),
         json = Definition.encode(stages, p["company"]),
         {name, data} = command(target, json),
         params = %{"shared" => p["shared"] || "false"},
         input = Map.put(ContractCall.encode(data), "shared", params["shared"] == "true"),
         true <- OpportunityViews.access?(actor, name, input),
         {:ok, receipt} <- ContractCall.form_command(actor, name, params, data, key),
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

  defp command(nil, json), do: {@save, %{definition: json}}

  defp command({id, n}, json),
    do: {@revise, %{definition: json, opportunity_view_id: id, expected_revision: n}}

  defp description(view, companies) do
    f = Jason.decode!(view.definition)
    stages = Enum.map_join(f["stages"], ", ", &String.capitalize/1)

    if f["company_id"],
      do: stages <> " · " <> (companies[f["company_id"]] || "Selected company"),
      else: stages
  end

  attr :panel, :map, required: true
  attr :pending, :map, required: true

  @spec saved(map()) :: Phoenix.LiveView.Rendered.t()
  def saved(assigns) do
    ~H"""
    <section
      :if={@panel.status == :unavailable}
      id="view-unavailable"
      role="alert"
      class="rounded-lg border border-line-faint p-4"
    >
      <%!-- LiveView needs a matching form to deliver the old draft during rejoin. --%>
      <form id="view-form" phx-change="draft-view" hidden>
        <input :if={@pending} type="hidden" name="recovery" value={@pending["recovery"]} />
      </form>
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
