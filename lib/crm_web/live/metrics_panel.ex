defmodule CrmWeb.MetricsPanel do
  @moduledoc "Organization policy editor. Business configuration has no customer values."
  use CrmWeb, :live_component
  alias CrmWeb.Live.{FormulaAdvice, MetricSettings}

  @timeout_ms 15_000

  @impl true
  def update(%{expired: token}, socket) do
    case socket.assigns[:advice] do
      %{phase: :waiting, token: ^token} -> {:ok, failed(socket)}
      _ -> {:ok, socket}
    end
  end

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    if Map.has_key?(socket.assigns, :s), do: {:ok, socket}, else: {:ok, load(socket, %{})}
  end

  defp load(socket, opts), do: put(socket, MetricSettings.load(socket.assigns.session, opts))

  defp put(socket, s),
    do:
      assign(clear(socket),
        choices: FormulaAdvice.choices(s),
        s: s,
        m: s && s.current,
        v: s && s.selected,
        message: nil
      )

  @impl true
  def handle_event(event, p, socket) do
    s = socket.assigns.s

    if s && CrmWeb.ContractCall.actor(socket.assigns.session) == {:ok, s.actor} do
      {:noreply, dispatch(event, p, s, socket)}
    else
      {:noreply, load(socket, %{})}
    end
  end

  defp clear(socket) do
    case socket.assigns[:advice] do
      %{phase: :waiting, token: token} -> cancel_async(socket, {:advice, token})
      _ -> socket
    end
    |> assign(advice: nil, message: nil)
  end

  defp submitted(socket, nil), do: failed(socket)
  defp submitted(socket, {:proposal, a}), do: assign(socket, :advice, a)

  defp submitted(socket, {:copy, next}) do
    put(socket, next) |> assign(:message, "Copied to the unsaved draft. Run tests before saving.")
  end

  defp failed(socket),
    do:
      assign(
        clear(socket),
        :message,
        "Suggestion unavailable. Check access and the latest draft, or preview again. Manual editing remains available."
      )

  @impl true
  def handle_async({:advice, token}, result, socket) do
    case socket.assigns.advice do
      %{phase: :waiting, token: ^token} = a -> {:noreply, finish(socket, a, result)}
      _ -> {:noreply, socket}
    end
  end

  defp finish(%{assigns: %{session: session, s: s}} = socket, a, result) do
    with :authorized <-
           if(CrmWeb.ContractCall.actor(session) == {:ok, s.actor},
             do: :authorized,
             else: :revoked
           ),
         true <- System.monotonic_time(:millisecond) < a.deadline,
         {:ok, {:ok, reply}} <- result,
         %{} = proposal <- FormulaAdvice.receive_reply(session, s, a, reply) do
      assign(socket, :advice, proposal)
    else
      :revoked -> load(socket, %{})
      _ -> failed(socket)
    end
  end

  defp dispatch(
         "ask_advice",
         %{"submission" => key} = p,
         %{key: key, formula: %{fields: %{}}, selected: %{definition: %{output_type: :money}}} = s,
         socket
       ) do
    case FormulaAdvice.preview(socket.assigns.session, s, socket.assigns.choices, p) do
      nil -> failed(socket)
      a -> assign(clear(socket), :advice, a)
    end
  end

  defp dispatch(
         "confirm_advice",
         %{"token" => t},
         s,
         %{assigns: %{advice: %{phase: :preview, token: t} = a, session: session}} = socket
       ) do
    if FormulaAdvice.current?(session, s, a) do
      send_update_after(socket.assigns.myself, [expired: t], @timeout_ms)

      pending =
        Map.merge(a, %{
          phase: :waiting,
          deadline: System.monotonic_time(:millisecond) + @timeout_ms
        })

      socket
      |> assign(:advice, pending)
      |> start_async({:advice, t}, fn -> FormulaAdvice.request(session, s, pending) end)
    else
      failed(socket)
    end
  end

  defp dispatch(
         event,
         %{"token" => t, "proposal" => attrs},
         s,
         %{assigns: %{advice: %{phase: :proposal, token: t, key: key} = a}} = socket
       )
       when (event == "check_advice" and key not in ~w(abv arr)) or
              (event == "copy_advice" and key in ~w(abv arr)) do
    submitted(socket, FormulaAdvice.submit(socket.assigns.session, s, a, attrs))
  end

  defp dispatch(
         "copy_advice",
         %{"token" => t} = params,
         s,
         %{assigns: %{advice: %{phase: :checked, token: t} = a}} = socket
       )
       when map_size(params) == 1 do
    submitted(socket, FormulaAdvice.copy_checked(socket.assigns.session, s, a))
  end

  defp dispatch("cancel_advice", _, _, socket), do: clear(socket)

  defp dispatch(event, _, _, socket)
       when event in ~w(ask_advice confirm_advice check_advice copy_advice),
       do: socket

  defp dispatch("kind", %{"kind" => k}, _, socket),
    do: load(socket, %{kind: Crm.CustomFields.Rules.kind(k)})

  defp dispatch("select", p, s, socket),
    do: load(socket, %{kind: s.kind, page: s.page, id: p["id"]})

  defp dispatch("page", %{"step" => step}, s, socket) when step in ["1", "-1"],
    do: load(socket, %{kind: s.kind, page: max(1, s.page + String.to_integer(step))})

  defp dispatch("version", %{"step" => step}, %{selected: %{} = v} = s, socket)
       when step in ["1", "-1"],
       do:
         load(socket, %{
           kind: s.kind,
           page: s.page,
           id: s.id,
           version: v.version + String.to_integer(step)
         })

  defp dispatch(
         "invalidate_preview",
         %{"submission" => key, "formula" => attrs},
         %{key: key, formula: %{fields: %{}}} = s,
         socket
       ) do
    put(socket, MetricSettings.edit(s, "change", attrs))
  end

  defp dispatch(
         "edit_rule",
         %{"submission" => key, "action" => action},
         %{key: key, formula: %{fields: %{}}} = s,
         socket
       ) do
    put(socket, MetricSettings.edit(s, action, %{}))
  end

  defp dispatch(
         event,
         %{"submission" => key} = params,
         %{key: key, formula: %{fields: %{}}} = s,
         socket
       )
       when event in ~w(preview_formula try_formula) do
    draft = MetricSettings.edit(s, "change", params["formula"] || %{})

    case if(draft.formula.preview == :invalid,
           do: draft,
           else: MetricSettings.preview(draft, event == "try_formula")
         ) do
      :refresh ->
        load(socket, %{kind: s.kind, page: s.page, id: s.id})
        |> assign(
          :message,
          "Check the latest revision, source versions and your permissions before retrying."
        )

      next ->
        put(socket, next)
    end
  end

  defp dispatch(action, %{"submission" => key} = p, %{key: key} = s, socket) do
    case MetricSettings.submit(socket.assigns.session, s, action, p["definition"] || %{}) do
      {:ok, next} ->
        put(socket, next) |> assign(:message, "Saved. Review the current policy below.")

      {:error, msg} ->
        assign(socket, :message, msg)
    end
  end

  defp dispatch(_, _, _, socket), do: load(socket, %{})

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id}>
      <header class="flex flex-wrap items-center justify-between gap-3">
        <h1 class="text-[22px] font-medium">Business metrics</h1>
        <button
          :if={@s && "define_metric" in @s.actions}
          class="btn btn-accent"
          phx-click="select"
          phx-target={@myself}
        ><.icon name="hero-plus" class="size-4" /> New metric</button>
      </header>
      <p :if={!@s}>
        To open metrics, request formula lookup or a metric administration action, both metric reads, and list and lookup access to companies or opportunities.
      </p>
      <div :if={@s}>
        <p class="my-3 max-w-prose text-fg-secondary">
          Versions are permanent business configuration. Exclude personal data, secrets and customer evidence. Only explicit grants allow access. ABV and ARR are independent of customer annual revenue.
        </p>
        <div class="flex flex-wrap gap-2">
          <button
            :for={k <- @s.kinds}
            class="btn btn-sm aria-pressed:btn-primary"
            aria-pressed={to_string(@s.kind == k)}
            phx-click="kind"
            phx-value-kind={k}
            phx-target={@myself}
          >{String.capitalize(to_string(k))}</button>
        </div>
        <div class={[
          "mt-5 grid min-w-0 items-start gap-4",
          @s.rows != [] && "xl:grid-cols-[15rem_minmax(0,1fr)]"
        ]}>
          <nav
            :if={@s.rows != [] || @s.page > 1}
            aria-label="Metric definitions"
            class="flex min-w-0 flex-col gap-2"
          >
            <button
              :for={row <- @s.rows}
              class="rounded-lg border border-line-soft bg-surface-3 p-3 text-left break-words hover:bg-surface-2 aria-pressed:border-line-strong aria-pressed:bg-surface-1"
              aria-pressed={to_string(@s.id == row.metric_id)}
              phx-click="select"
              phx-value-id={row.metric_id}
              phx-target={@myself}
            >
              {row.definition.name}<span class="block text-xs text-fg-secondary">{row.definition.key} · {if row.enabled,
                do: "Enabled",
                else: "Off"}</span>
            </button>
            <button
              :if={@s.page > 1}
              class="btn btn-sm"
              phx-click="page"
              phx-value-step="-1"
              phx-target={@myself}
            >Previous page</button>
            <button
              :if={length(@s.rows) == 10}
              class="btn btn-sm"
              phx-click="page"
              phx-value-step="1"
              phx-target={@myself}
            >Next page</button>
          </nav>
          <div class="min-w-0 space-y-4 rounded-lg border border-line-soft bg-surface-3 p-4">
            <p :if={@message} role="status" class="rounded-md bg-surface-1 p-3">{@message}</p>
            <div :if={@m} class="space-y-2 break-words">
              <h2 class="text-lg font-medium">{@m.definition.key} · Revision {@m.revision}</h2>
              <p :if={@s.active}>
                Active v{@m.active_version} · {@s.active.definition.name} · effective {Date.to_iso8601(
                  @m.effective_date
                )} · {if @m.enabled, do: "Enabled", else: "Disabled"}
              </p>
              <p :if={!@s.active}>No active version</p>
              <p :if={@s.dependency}>Table dependencies · {@s.dependency.status}</p>
              <button
                :if={@s.active && "set_metric_enabled" in @s.actions}
                class="btn btn-sm"
                phx-target={@myself}
                phx-click="set_metric_enabled"
                phx-value-submission={@s.key}
              >{if @m.enabled, do: "Disable", else: "Enable"}</button>
              <div class="flex flex-wrap items-center gap-2">
                <button
                  :if={@v.version > 1}
                  class="btn btn-sm"
                  phx-click="version"
                  phx-value-step="-1"
                  phx-target={@myself}
                >Older</button>
                <strong>Version {@v.version} · {cond do
                  @v.version == @m.active_version -> "Active"
                  @v.version == @m.version -> "Draft"
                  true -> "Archived"
                end}</strong>
                <button
                  :if={@v.version < @m.version}
                  class="btn btn-sm"
                  phx-click="version"
                  phx-value-step="1"
                  phx-target={@myself}
                >Newer</button>
              </div>
              <p>
                {@v.definition.name} ({@v.definition.abbreviation}) · {@v.definition.mode} · {@v.definition.output_type} · {@v.definition.aggregation} · {Enum.join(
                  @v.definition.surfaces,
                  ", "
                )}
              </p>
              <p>{@v.definition.meaning}</p>
              <button
                :if={
                  @v.version < @m.version && @v.version != @m.active_version &&
                    "restore_metric_version" in @s.actions
                }
                class="btn btn-sm"
                phx-click="restore_metric_version"
                phx-value-submission={@s.key}
                phx-target={@myself}
              >Copy to new draft</button>
              <form
                :if={
                  @v.version == @m.version && @m.version != @m.active_version &&
                    @v.definition.mode == :manual && "activate_manual_metric" in @s.actions
                }
                id="activate-metric"
                phx-submit="activate_manual_metric"
                phx-target={@myself}
                class="flex flex-wrap items-end gap-3"
              >
                <input type="hidden" name="submission" value={@s.key} />
                <label>Effective date<input
                  required
                  class="input block"
                  type="date"
                  name="definition[effective_date]"
                /></label>
                <label><input required type="checkbox" name="definition[confirmed]" value="true" />
                I reviewed v{@v.version}</label>
                <button class="btn btn-accent">Activate</button>
              </form>
              <section
                :if={@v.definition.mode == :formula}
                class="min-w-0 space-y-3 rounded-lg border border-border p-4"
                aria-labelledby="formula-title"
              >
                <h3 id="formula-title" class="font-semibold">Formula · Synthetic examples</h3>
                <p :if={@v.definition.key in ~w(abv arr)} class="text-fg-secondary">
                  Template only. Live activation is unavailable. ABV caps actual months at 12 across December. ARR proposes monthly recurring revenue × 12.
                </p>
                <p :if={!@s.formula}>
                  No formula is available to review here. Editing requires the latest unsaved draft and save access. Saved rules require formula lookup and access to their sources.
                </p>
                <div :if={@s.formula} class="min-w-0 space-y-3">
                  <CrmWeb.FormulaPanel.advice
                    :if={@s.formula.fields && @v.definition.output_type == :money}
                    s={@s}
                    target={@myself}
                    a={@advice}
                    choices={@choices}
                  />
                  <CrmWeb.FormulaPanel.editor
                    :if={
                      !match?(
                        %{phase: phase, key: key}
                        when phase in [:proposal, :checked] and key not in ~w(abv arr),
                        @advice
                      )
                    }
                    s={@s}
                    target={@myself}
                  />
                  <form
                    :if={@s.formula.activate}
                    id="activate-formula"
                    phx-submit="activate_metric_formula"
                    phx-target={@myself}
                    class="flex flex-wrap items-end gap-3"
                  >
                    <input type="hidden" name="submission" value={@s.key} />
                    <input
                      type="hidden"
                      name="definition[review_digest]"
                      value={@s.formula.saved.review_digest}
                    />
                    <label>Effective date<input
                      required
                      type="date"
                      class="input block"
                      name="definition[effective_date]"
                    /></label>
                    <label><input required type="checkbox" name="definition[confirmed]" value="true" />
                    I reviewed v{@v.version} at revision {@m.revision}</label>
                    <button class="btn btn-accent">Activate reviewed version</button>
                  </form>
                  <button
                    class="btn btn-sm"
                    phx-click="select"
                    phx-value-id={@s.id}
                    phx-target={@myself}
                  >Refresh from saved version</button>
                </div>
              </section>
            </div>
            <form
              :if={
                (!@m && "define_metric" in @s.actions) ||
                  (@m && @v.version == @m.version && "revise_metric" in @s.actions)
              }
              id={"metric-editor-#{@s.key}"}
              phx-submit={if @m, do: "revise_metric", else: "define_metric"}
              phx-target={@myself}
              class="grid min-w-0 gap-3 [grid-template-columns:repeat(auto-fit,minmax(min(100%,14rem),1fr))]"
            >
              <input type="hidden" name="submission" value={@s.key} />
              <label :if={!@m}>Stable key<input
                required
                class="input block w-full"
                name="definition[key]"
                placeholder="abv, arr or a custom key"
              /></label>
              <label
                :for={
                  {k, label} <- [
                    name: "Label",
                    abbreviation: "Abbreviation",
                    meaning: "Business meaning"
                  ]
                }
                class="min-w-0"
              >{label}<input
                required
                class="input block w-full"
                name={"definition[#{k}]"}
                value={@v && Map.get(@v.definition, k)}
              /></label>
              <label
                :for={
                  {k, label, options} <- [
                    {:mode, "Mode", ~w(manual formula)},
                    {:output_type, "Output", ~w(money number percent)},
                    {:aggregation, "Aggregation", ~w(none sum average min max)}
                  ]
                }
                :if={!@m || k == :aggregation}
              >
                {label}<select name={"definition[#{k}]"} class="select block w-full"><option
                  :for={o <- options}
                  value={o}
                  selected={@v && to_string(Map.get(@v.definition, k)) == o}
                >
                  {o}
                </option></select>
              </label>
              <fieldset class="flex flex-wrap gap-4">
                <legend>Allowed surfaces</legend><label :for={k <- ~w(table detail)}><input
                  type="checkbox"
                  name={"definition[#{k}]"}
                  value="true"
                  checked={@v && k in @v.definition.surfaces}
                /> {k}</label>
              </fieldset>
              <button class="btn btn-accent self-end">{if @m,
                do: "Save successor draft",
                else: "Create draft"}</button>
            </form>
          </div>
        </div>
      </div>
      <.live_component
        module={CrmWeb.BookingPanel}
        id="annual-plans"
        session={@session}
        company={nil}
      />
    </section>
    """
  end
end
