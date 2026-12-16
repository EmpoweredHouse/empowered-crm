defmodule CrmWeb.ExplanationPanel do
  @moduledoc """
  One calculation at a time. Direct records use :detail. A linked company uses
  {surface, view_id, revision, metric_id} with surface :detail or :table.
  Selection, cursors and replay belong to this component instance only.
  """
  use CrmWeb, :live_component
  alias Crm.Explanations.{Access, Reference}
  alias CrmWeb.ContractCall, as: Call

  @spec column(map()) :: map()
  def column(m) do
    %{
      action: action(:company, m.definition),
      surfaces: m.definition.surfaces,
      effective: m.effective_date,
      enabled: m.enabled
    }
  end

  @spec linked(map(), list(), map() | nil, atom()) :: list()
  def linked(_, _, nil, _), do: []
  def linked(_, [], _, _), do: []

  def linked(actor, fields, %{workspace_view_id: view, revision: revision}, surface) do
    for %{now: now} <- [Reference.runtime()],
        %{field_id: "metric:" <> metric, name: name, explanation: column} <- fields,
        column.enabled,
        column.action != nil,
        column.effective != nil,
        not Date.after?(column.effective, DateTime.to_date(now)),
        to_string(surface) in column.surfaces,
        Access.allowed?(actor, column.action, %{view_id: view}),
        do: %{name: name, metric: metric, scope: {surface, view, revision, metric}}
  end

  @spec opportunity_preview?(map()) :: boolean()
  def opportunity_preview?(actor),
    do: permitted?(actor, :opportunity, :detail) and Reference.runtime() != nil

  @impl true
  def update(%{tick: generation}, socket) do
    if socket.assigns.generation == generation do
      schedule(socket.assigns.id, generation)
      {:ok, read(socket, :check)}
    else
      {:ok, socket}
    end
  end

  def update(%{recheck: true}, socket), do: {:ok, read(socket, :check)}

  def update(assigns, socket) do
    socket =
      assign_new(socket, :generation, fn ->
        generation = make_ref()
        if connected?(socket), do: schedule(assigns.id, generation)
        generation
      end)

    changed =
      Enum.any?(
        [:scope, :record, :subject, :session],
        &(Map.has_key?(assigns, &1) and socket.assigns[&1] != assigns[&1])
      )

    launch = assigns[:launch] && assigns.launch != socket.assigns[:launch]
    socket = assign(socket, assigns)
    socket = if changed || launch, do: reset(socket, 1), else: socket

    if launch do
      {:table, _, _, metric} = assigns.scope
      {:ok, socket |> read({"open", %{"metric" => metric}}) |> focus()}
    else
      {:ok, read(socket, :check)}
    end
  end

  defp schedule(id, generation),
    do: Phoenix.LiveView.send_update_after(__MODULE__, [id: id, tick: generation], 15_000)

  defp reset(socket, page),
    do:
      assign(socket,
        page: page,
        choices: [],
        more: false,
        selected: nil,
        result: nil,
        copy: false,
        history: false,
        cursor: nil,
        replay: false
      )

  @impl true
  def handle_event(event, params, socket) do
    socket = read(socket, {event, params})
    {:noreply, focus(socket)}
  end

  defp focus(socket) do
    a = socket.assigns

    target =
      cond do
        a.selected -> a.id <> "-status"
        a[:return_to] -> a.return_to
        true -> a.id <> "-title"
      end

    push_event(socket, "focus-" <> a.id, %{target: target})
  end

  defp read(socket, action) do
    a = socket.assigns

    with {:ok, %{subject: subject} = actor} when subject == a.subject <- Call.actor(a.session),
         %{now: now} <- Reference.runtime() do
      checked =
        Crm.ReadModels.consistent(fn ->
          socket |> navigate(action) |> catalogue(actor, now) |> select_result(actor, action)
        end)

      if Call.actor(a.session) == {:ok, actor}, do: checked, else: reset(socket, 1)
    else
      _ -> reset(socket, 1)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error, Jason.DecodeError] -> reset(socket, 1)
  end

  defp navigate(socket, {"more", _}), do: reset(socket, socket.assigns.page + 1)
  defp navigate(socket, {"back", _}), do: reset(socket, max(1, socket.assigns.page - 1))
  defp navigate(socket, {"close", _}), do: reset(socket, socket.assigns.page)
  defp navigate(socket, _), do: socket

  defp catalogue(socket, actor, now) do
    a = socket.assigns
    {kind, _} = a.record

    {rows, more} =
      if permitted?(actor, kind, a.scope),
        do: metrics(actor, kind, a.scope, a.page),
        else: {[], false}

    choices =
      for m <- rows,
          m.enabled,
          m.effective_date != nil,
          not Date.after?(m.effective_date, DateTime.to_date(now)),
          choice = choice(m, a.record, a.scope),
          choice != nil,
          Access.allowed?(actor, choice.action, choice.params),
          do: choice

    assign(socket, choices: choices, more: more)
  end

  defp permitted?(actor, kind, scope) do
    actions =
      if kind == :company,
        do: ["crm.explain_company_abv", "crm.explain_company_metric"],
        else: ["crm.explain_opportunity_metric"]

    view = if scope == :detail, do: nil, else: :linked
    Enum.any?(actions, &Access.allowed?(actor, &1, %{view_id: view}))
  end

  defp metrics(actor, kind, :detail, page) do
    rows = Call.rows(actor, "crm.list_metrics", %{record_kind: kind, page: page, page_size: 20})
    {rows, length(rows) == 20}
  end

  defp metrics(actor, :company, {surface, id, revision, metric}, _)
       when surface in [:table, :detail] and is_binary(id) and is_integer(revision) and
              is_binary(metric) do
    with {:ok, ^revision} <- Access.view(actor, %{view_id: id}, metric),
         %{} = m <- Call.row(actor, "crm.find_metric", %{metric_id: metric}) do
      {[m], false}
    else
      _ -> {[], false}
    end
  end

  defp metrics(_, _, _, _), do: {[], false}

  defp choice(m, {kind, id}, scope) do
    {surface, view} = surface(scope)
    d = m.definition
    action = action(kind, d)

    if action && d.record_kind == kind && to_string(surface) in d.surfaces &&
         (is_nil(view) || "table" in d.surfaces) do
      target = if kind == :company, do: %{company_id: id}, else: %{opportunity_id: id}
      params = Map.merge(target, %{surface: surface, view_id: view})
      params = if d.key == "abv", do: params, else: Map.put(params, :metric_id, m.metric_id)

      %{
        id: m.metric_id,
        name: if(d.key == "abv", do: "Annualized booking value (ABV)", else: d.name),
        params: params,
        action: action
      }
    end
  end

  defp surface(:detail), do: {:detail, nil}
  defp surface({s, id, _, _}), do: {s, id}
  defp action(:company, %{key: "abv", mode: :manual}), do: "crm.explain_company_abv"
  defp action(_, %{key: key}) when key in ["abv", "arr"], do: nil
  defp action(:company, %{mode: :formula}), do: "crm.explain_company_metric"
  defp action(:opportunity, %{mode: :formula}), do: "crm.explain_opportunity_metric"
  defp action(_, _), do: nil

  defp select_result(socket, actor, action) do
    a = socket.assigns

    id =
      case action do
        {"open", %{"metric" => id}} -> id
        _ -> a.selected && a.selected.id
      end

    case Enum.find(a.choices, &(&1.id == id)) do
      nil ->
        assign(socket,
          selected: nil,
          result: nil,
          copy: false,
          cursor: nil,
          history: false,
          replay: false
        )

      choice ->
        fetch(socket, actor, choice, action)
    end
  end

  defp fetch(socket, actor, choice, action) do
    replay = Access.allowed?(actor, choice.action, Map.put(choice.params, :reference, true))
    socket = assign(socket, selected: choice, replay: replay)

    with {ref, cursor, history, copy} <- request(action, socket.assigns),
         true <- is_nil(ref) or replay,
         params = Map.merge(choice.params, %{reference: ref, cursor: cursor}),
         %{metric_id: id} = row when id == choice.id <- Call.row(actor, choice.action, params) do
      assign(socket, result: row, history: history, copy: copy, cursor: cursor)
    else
      _ -> assign(socket, result: nil, history: false, copy: false, cursor: nil)
    end
  end

  defp request({"open", _}, _), do: current()
  defp request({"current", _}, _), do: current()

  defp request({"replay", %{"reference" => ref}}, _) when byte_size(ref) in 1..2048,
    do: {String.trim(ref), nil, true, false}

  defp request({"next", _}, %{result: %{next_cursor: cursor, reference: ref}})
       when is_binary(cursor), do: {ref, cursor, true, false}

  defp request({"first", _}, %{result: %{reference: ref}}), do: {ref, nil, true, false}
  defp request({"copy", _}, %{result: %{reference: ref}} = a), do: {ref, a.cursor, true, true}
  defp request(:check, %{result: nil}), do: :unavailable
  defp request(:check, %{history: true} = a), do: {a.result.reference, a.cursor, true, a.copy}
  defp request(:check, _), do: current()
  defp request(_, _), do: :unavailable
  defp current, do: {nil, nil, false, false}

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id={@id}
      class="min-w-0 text-sm [overflow-wrap:anywhere]"
      phx-hook=".Calculation"
    >
      <p :if={assigns[:preview] && @choices == [] && !@more && @page == 1} role="status">
        No calculations available.
      </p>
      <div
        :if={(@choices != [] or @more or @page > 1) and (!assigns[:launch] or @selected != nil)}
        class="space-y-3 border-t px-2 py-4"
      >
        <h3 id={@id <> "-title"} tabindex="-1" class="font-semibold">
          {assigns[:heading] || "Calculations"}
        </h3>
        <div
          :for={choice <- @choices}
          :if={!assigns[:launch]}
          class="flex flex-wrap items-center justify-between gap-2"
        >
          <span>{choice.name}</span>
          <button
            type="button"
            class="btn btn-sm"
            aria-label={"Explain " <> choice.name}
            phx-target={@myself}
            phx-click="open"
            phx-value-metric={choice.id}
          >Explain</button>
        </div>
        <p :if={@choices == []}>No calculations on this page.</p>
        <.control :if={@page > 1} event="back" target={@myself}>Previous metrics</.control>
        <.control :if={@more} event="more" target={@myself}>More metrics</.control>
        <div :if={@selected} class="space-y-3 rounded-lg bg-base-200 p-3">
          <h4 id={@id <> "-status"} tabindex="-1" class="font-semibold">{@selected.name}</h4>
          <p :if={!@result} role="alert">
            Unavailable. Check your access, source data and reference expiry.
          </p>
          <CrmWeb.CalculationEvidence.result
            :if={@result}
            id={@id <> "-result"}
            row={@result}
            history={@history}
          />
          <div class="flex flex-wrap gap-2">
            <.control :if={@cursor} event="first" target={@myself}>First lines</.control>
            <.control :if={@result && Map.get(@result, :next_cursor)} event="next" target={@myself}>
              Next lines
            </.control>
            <.control event="current" target={@myself}>Current result</.control>
            <.control :if={@result && @replay} event="copy" target={@myself}>Show reference</.control>
          </div>
          <label :if={@copy} class="block">
            Copy this private reference
            <input
              id={@id <> "-copy"}
              class="input w-full min-w-0"
              readonly
              autocomplete="off"
              value={@result.reference}
            />
          </label>
          <form
            :if={@replay}
            id={@id <> "-replay"}
            phx-submit="replay"
            method="post"
            phx-target={@myself}
            autocomplete="off"
            phx-auto-recover="ignore"
            class="space-y-2"
          >
            <label class="block">
              Paste your reference for this calculation
              <input
                class="input w-full min-w-0"
                type="password"
                name="reference"
                maxlength="2048"
                required
                autocomplete="off"
                spellcheck="false"
              />
            </label>
            <button type="submit" class="btn btn-sm">Replay result</button>
          </form>
          <.control event="close" target={@myself}>Close</.control>
        </div>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Calculation">
        export default {
          mounted() {
            this.handleEvent("focus-" + this.el.id, ({target}) => {
              this.el.querySelector("form")?.reset()
              const copy = document.getElementById(this.el.id + "-copy")
              if (copy) { copy.focus(); copy.select() }
              else document.getElementById(target)?.focus()
            })
          },
          disconnected() { this.el.hidden = true; this.el.querySelector("form")?.reset() },
          reconnected() { this.el.hidden = false }
        }
      </script>
    </section>
    """
  end

  defp control(assigns) do
    ~H"""
    <button type="button" class="btn btn-sm" phx-click={@event} phx-target={@target}>{render_slot(
      @inner_block
    )}</button>
    """
  end
end
