defmodule CrmWeb.MetricsPanel do
  @moduledoc "Organization policy editor. Business configuration has no customer values."
  use CrmWeb, :live_component
  alias CrmWeb.Live.MetricSettings

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    if Map.has_key?(socket.assigns, :s), do: {:ok, socket}, else: {:ok, load(socket, %{})}
  end

  defp load(socket, opts), do: put(socket, MetricSettings.load(socket.assigns.session, opts))

  defp put(socket, s),
    do: assign(socket, s: s, m: s && s.current, v: s && s.selected, message: nil)

  @impl true
  def handle_event(event, p, socket) do
    s = socket.assigns.s

    if s && CrmWeb.ContractCall.actor(socket.assigns.session) == {:ok, s.actor} do
      {:noreply, dispatch(event, p, s, socket)}
    else
      {:noreply, load(socket, %{})}
    end
  end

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
    <section id={@id} class="mx-auto w-full max-w-5xl min-w-0 overflow-y-auto p-4 md:p-8">
      <.link href="/settings/accounts" class="text-fg-secondary">Settings</.link>
      <h1 class="mt-2 text-xl font-semibold">Organization metrics</h1>
      <p :if={!@s}>Metric administration and independent metric and record reads are required.</p>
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
        <div class="mt-5 grid min-w-0 gap-6 md:grid-cols-[15rem_minmax(0,1fr)]">
          <nav aria-label="Metric definitions" class="flex min-w-0 flex-col gap-2">
            <button
              :if={"define_metric" in @s.actions}
              class="btn btn-sm"
              phx-click="select"
              phx-target={@myself}
            >New metric</button>
            <button
              :for={row <- @s.rows}
              class="rounded-md border border-line-faint p-3 text-left break-all aria-pressed:bg-surface-1"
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
          <div class="min-w-0 space-y-4">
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
                <button class="btn btn-primary">Activate</button>
              </form>
              <p :if={@v.definition.mode == :formula}>Formula drafts cannot be activated here.</p>
            </div>
            <form
              :if={
                (!@m && "define_metric" in @s.actions) ||
                  (@m && @v.version == @m.version && "revise_metric" in @s.actions)
              }
              id={"metric-editor-#{@s.key}"}
              phx-submit={if @m, do: "revise_metric", else: "define_metric"}
              phx-target={@myself}
              class="grid min-w-0 gap-3 sm:grid-cols-2"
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
              <fieldset class="flex gap-4">
                <legend>Allowed surfaces</legend><label :for={k <- ~w(table detail)}><input
                  type="checkbox"
                  name={"definition[#{k}]"}
                  value="true"
                  checked={@v && k in @v.definition.surfaces}
                /> {k}</label>
              </fieldset>
              <button class="btn btn-primary self-end">{if @m,
                do: "Save successor draft",
                else: "Create draft"}</button>
            </form>
          </div>
        </div>
      </div>
    </section>
    """
  end
end
