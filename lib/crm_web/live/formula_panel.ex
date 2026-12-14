defmodule CrmWeb.FormulaPanel do
  @moduledoc "Rule editing and review for synthetic examples."
  use CrmWeb, :html
  alias CrmWeb.Live.FormulaEditor, as: Editor
  @spec advice(map()) :: Phoenix.LiveView.Rendered.t()
  def advice(assigns) do
    ~H"""
    <section
      aria-labelledby="advice-title"
      class="min-w-0 space-y-3 rounded-md border border-border p-3"
    >
      <h4 id="advice-title" class="font-semibold">Optional draft assistance · EUR monthly rules</h4>
      <p class="text-sm">
        OpenRouter · Azure GPT-6.1 Terra. Off unless provisioned. Only the displayed request leaves CRM. Manual tests stay local.
      </p>
      <form
        :if={!@a}
        id="ask-advice"
        phx-submit="ask_advice"
        phx-target={@target}
        class="min-w-0 space-y-3"
      >
        <input type="hidden" name="submission" value={@s.key} />
        <label class="block min-w-0">
          Describe the rule
          <select name="description" required class="select block w-full min-w-0">
            <option value="">Choose a synthetic description</option>
            <option :for={label <- Crm.Metrics.Proposal.goals()} value={label}>{label}</option>
          </select>
        </label>
        <label class="block min-w-0">
          Coverage period
          <select name="period" required class="select block w-full min-w-0">
            <option value="">Choose how long to count charges</option>
            <option
              :for={period <- Crm.Metrics.Proposal.periods(@s.selected.definition.key)}
              value={period}
            >
              {period}
            </option>
          </select>
        </label>
        <div
          :if={@s.selected.definition.key not in ~w(abv arr)}
          class="grid min-w-0 gap-2 sm:grid-cols-2"
        >
          <label :for={{name, unit} <- [{"rate", "EUR/month"}, {"months", "month"}]} class="min-w-0">
            Approve {name} · {unit}
            <select name={name} class="select block w-full min-w-0">
              <option value="">Synthetic constant</option>
              <option
                :for={{token, source} <- @choices}
                :if={source.binding["unit"] == unit}
                value={token}
              >
                {source.name}
              </option>
            </select>
          </label>
          <p class="text-sm">For annual rules leave months as a synthetic constant.</p>
        </div>
        <button class="btn btn-sm">Preview request</button>
      </form>
      <div :if={@a} class="min-w-0 space-y-2" aria-live="polite">
        <div :if={@a.phase == :preview}>
          <p>Exact request body · confirm once to send</p>
          <pre
            id="outbound"
            class="my-2 max-h-64 overflow-auto text-xs break-all whitespace-pre-wrap"
            tabindex="0"
          >{@a.body}</pre>
          <button
            class="btn btn-primary"
            id="confirm-advice"
            phx-click="confirm_advice"
            phx-value-token={@a.token}
            phx-target={@target}
          >Confirm and send</button>
        </div>
        <p :if={@a.phase == :waiting} role="status">Waiting for a suggestion…</p>
        <.proposal :if={@a.phase == :proposal} a={@a} f={@a.fields} target={@target} />
        <form :if={@a.phase == :checked} id="proposal" phx-submit="copy_advice" phx-target={@target}>
          <input type="hidden" name="token" value={@a.token} />
          <p class="break-words">{rule(@a.fields, "r")}</p>
          <p role="status">Your expected total matches the local calculation of {@a.display}.</p>
          <p>Copy replaces unsaved edits and clears previous tests. It does not save or activate.</p>
          <button class="btn btn-primary">Copy to draft</button>
        </form>
        <button class="btn btn-sm" phx-click="cancel_advice" phx-target={@target}>Cancel</button>
      </div>
    </section>
    """
  end

  defp proposal(assigns) do
    ~H"""
    <form
      id="proposal"
      phx-submit={if @a.key in ~w(abv arr), do: "copy_advice", else: "check_advice"}
      phx-target={@target}
      class="min-w-0 space-y-3"
    >
      <input type="hidden" name="token" value={@a.token} />
      <h5 class="font-semibold">Suggested rule · unsaved</h5>
      <p class="break-words">{rule(@f, "r")}</p>
      <p>{@a.question}</p>
      <p :for={{k, v} <- @a.example_inputs} :if={@a.key in ~w(abv arr)}>
        {Editor.label(@f, k)} · {@a.bindings[k]["unit"]} · {v}
      </p>
      <p :if={@a.display}>Original example · calculated locally · {@a.display}</p>
      <p :if={@a.key not in ~w(abv arr)}>
        Calculate the expected total independently. Check it locally or cancel to return to your unchanged draft.
      </p>
      <p :if={@a.key in ~w(abv arr)}>
        Only required local test cases are copied. These inputs are synthetic.
      </p>
      <.entry
        :for={
          {path, %{"choice" => "constant"} = node} <-
            Enum.filter(@f.nodes, fn {_, n} -> n["choice"] == "constant" end)
        }
        label={"#{position(path)} · #{node["unit"]}"}
        name={"proposal[nodes][#{path}][value]"}
        value={node["value"]}
      />
      <fieldset :for={{c, i} <- Enum.with_index(@f.cases)} class="min-w-0">
        <legend>Synthetic case {i + 1}</legend>
        <.example
          f={@f}
          c={c}
          prefix={"proposal[cases][#{i}]"}
          bindings={Editor.bindings(@f)}
          expected
        />
      </fieldset>
      <p :if={@a.error} role="alert" class="text-error break-words">{@a.error}</p>
      <button :if={@a.key not in ~w(abv arr)} class="btn btn-primary">Check total</button>
      <div :if={@a.key in ~w(abv arr)}>
        <p>Copy replaces unsaved edits and clears previous tests. It does not save or activate.</p>
        <button class="btn btn-primary">Copy to draft</button>
      </div>
    </form>
    """
  end

  def editor(assigns) do
    formula = assigns.s.formula
    f = formula.fields || formula.review

    assigns =
      assign(assigns,
        f: f,
        state: formula,
        editing: !!formula.fields,
        bindings: Editor.bindings(f),
        form: to_form(%{}, as: :formula)
      )

    ~H"""
    <p :if={@state.saved}>Saved v{@s.selected.version} · {@state.saved.validation_status}</p>
    <p class="text-sm text-fg-secondary">
      Use synthetic examples only. Leave an input blank for Unknown. Zero is a known value. Enter money as 20000 or 20,000.50.
    </p>
    <.form
      for={@form}
      id={"formula-editor-#{@s.key}"}
      phx-change="invalidate_preview"
      phx-submit="preview_formula"
      phx-target={@target}
      class="min-w-0 space-y-5"
    >
      <input type="hidden" name="submission" value={@s.key} />
      <fieldset disabled={!@editing} class="min-w-0 space-y-4">
        <legend class="pb-2 font-semibold">Business rule</legend>
        <div :if={@editing && @s.selected.definition.key == "abv"} class="flex flex-wrap gap-2">
          <.action action="monthly" s={@s} target={@target}>Load monthly example</.action>
          <.action action="daily" s={@s} target={@target}>Load day-rate example</.action>
          <span class="text-sm text-fg-secondary">Loading an example replaces unsaved edits.</span>
        </div>
        <p class="rounded-md bg-surface-1 p-3 break-words">{rule(@f, "r")}</p>
        <div class="grid gap-3 sm:grid-cols-2">
          <.entry label="Output unit" name="formula[unit]" value={@f.unit} />
          <.entry label="Rule version" name="formula[version]" value={@f.version} type="number" />
        </div>
        <details id="formula-rule" open={@s.selected.definition.key not in ~w(abv arr)}>
          <summary class="cursor-pointer font-medium">Rule and field bindings</summary>
          <p class="my-2 text-sm text-fg-secondary">
            Choose an operation, a fixed value or an available field. Changing the operation replaces its inputs. Use an ISO currency, rate such as EUR/month, month, day, day/month, boolean or ratio.
          </p>
          <div
            :for={{path, n} <- Enum.sort(@f.nodes)}
            class={[
              "my-2 grid min-w-0 gap-2 border-l border-border pl-2 sm:grid-cols-3",
              byte_size(path) > 1 && "sm:ml-3",
              byte_size(path) > 2 && "sm:ml-6"
            ]}
          >
            <label class="min-w-0 text-sm">
              {position(path)}
              <select name={"formula[nodes][#{path}][choice]"} class="select block w-full min-w-0">
                <option
                  :for={{key, label} <- options(@f, n)}
                  value={key}
                  selected={key == n["choice"]}
                >
                  {label}
                </option>
              </select>
            </label>
            <.entry
              :if={n["choice"] == "constant"}
              label={"#{position(path)} value"}
              name={"formula[nodes][#{path}][value]"}
              value={n["value"]}
            />
            <.entry
              :if={n["choice"] == "constant"}
              label={"#{position(path)} unit"}
              name={"formula[nodes][#{path}][unit]"}
              value={n["unit"]}
            />
          </div>
        </details>
        <section class="space-y-2">
          <h4 class="font-medium">Yearly benchmarks</h4>
          <p class="text-sm text-fg-secondary">
            Use one row per source and start year. Name sources with lowercase letters, digits and underscores. Select the source in Rule and field bindings. Both dates count. A change to a saved value or period needs a new version.
          </p>
          <fieldset
            :for={{row, i} <- Enum.with_index(@f.rows)}
            class="grid min-w-0 gap-2 rounded-md border border-border p-3 sm:grid-cols-3"
          >
            <legend>Benchmark {i + 1}</legend>
            <.entry
              :for={
                {k, label, type} <- [
                  {"source", "Source", "text"},
                  {"year", "Year", "number"},
                  {"version", "Version", "number"},
                  {"value", "Days", "text"},
                  {"unit", "Unit", "text"},
                  {"from", "Valid from", "date"},
                  {"through", "Valid through", "date"}
                ]
              }
              label={label}
              type={type}
              name={"formula[rows][#{i}][#{k}]"}
              value={row[k]}
            />
            <.action :if={@editing} action={"remove-year:#{i}"} s={@s} target={@target}>
              Remove year {row["year"]}
            </.action>
          </fieldset>
          <.action :if={@editing && length(@f.rows) < 32} action="add-year" s={@s} target={@target}>
            Add year
          </.action>
        </section>
        <section :if={@editing} class="min-w-0 space-y-3 rounded-lg bg-surface-1 p-3">
          <h4 class="font-semibold">Try an example</h4>
          <.example f={@f} c={@f.trial} prefix="formula[trial]" bindings={@bindings} />
          <div class="flex flex-wrap items-center gap-2">
            <button
              type="button"
              class="btn btn-sm"
              phx-click="try_formula"
              phx-value-submission={@s.key}
              phx-target={@target}
            >Calculate</button>
            <output :if={@state.trial} id="trial-result" class="font-semibold">{Editor.display(
              @f.unit,
              @state.trial
            )}</output>
            <.action
              :if={@state.trial && @state.trial != "error" && length(@f.cases) < 20}
              action="add-case"
              s={@s}
              target={@target}
            >
              Add as test case
            </.action>
          </div>
        </section>
        <h4 class="font-semibold">Test cases · {length(@f.cases)} of 20</h4>
        <p class="text-sm text-fg-secondary">
          Enter an expected amount or “unknown”. Keep the required template scenarios.
        </p>
        <fieldset
          :for={{c, i} <- Enum.with_index(@f.cases)}
          class="min-w-0 space-y-2 border-t border-border pt-2"
        >
          <legend class="pr-2 font-medium">Case {i + 1}</legend>
          <.example f={@f} c={c} prefix={"formula[cases][#{i}]"} bindings={@bindings} expected />
          <.action
            :if={@editing && length(@f.cases) > 1}
            action={"remove-case:#{i}"}
            target={@target}
            s={@s}
          >
            Remove case {i + 1}
          </.action>
        </fieldset>
        <button :if={@editing} class="btn btn-primary" phx-disable-with="Checking…">Run tests</button>
      </fieldset>
    </.form>
    <div aria-live="polite" class="space-y-3">
      <p :if={@state.preview == :invalid} role="alert">
        Check the rule and units, amounts (up to six decimal places for money) and dates. Each benchmark needs a matching source, year and valid period.
      </p>
      <p :if={@state.preview == :benchmark_conflict} role="alert">
        A saved benchmark already uses this source, year and version. Increase its version or restore the original value and dates.
      </p>
      <p :if={@state.preview == :unavailable}>
        A source is unavailable. Refresh access or create a successor with current bindings.
      </p>
      <div :if={match?({:ok, _}, @state.preview)} class="space-y-3">
        <strong>{if elem(@state.preview, 1).passed,
          do: "Examples passed",
          else: "Review required. All mandatory examples and a known result must pass."}</strong>
        <div class="overflow-x-auto">
          <table class="table table-sm w-full text-left tabular-nums" id="formula-results">
            <caption class="sr-only">Synthetic test results</caption>
            <thead>
              <tr>
                <th>Case</th><th>Start</th><th>Expected</th><th>Actual</th><th>Result</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={{r, i} <- Enum.with_index(elem(@state.preview, 1).results, 1)}>
                <th>{i}</th><td>{r.date}</td><td>{Editor.display(@f.unit, r.expected)}</td><td>
                  {Editor.display(@f.unit, r.actual)}
                </td>
                <td class={["font-semibold", !r.pass && "text-error"]}>
                  {if r.pass, do: "Pass", else: "Fail"}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <div :if={@editing}>
          <p>Saving freezes the rule and cases. To edit a saved version, create a successor draft.</p>
          <button
            class="btn btn-primary"
            phx-click="save_metric_formula"
            phx-value-submission={@s.key}
            phx-target={@target}
          >Save reviewed draft</button>
        </div>
      </div>
    </div>
    <section
      :if={@state.activate}
      id="activation-review"
      class="space-y-2 border-t border-border pt-4"
    >
      <h4 class="font-semibold">Review changes before activation</h4>
      <p :if={@s.active}>
        Active v{@s.active.version} · {@s.active.definition.name} · {@s.active.definition.aggregation} · {Enum.join(
          @s.active.definition.surfaces,
          ", "
        )}
      </p>
      <p :if={@state.previous}>{summary(@state.previous)}</p>
      <p :if={@state.previous} class="font-medium">{changes(@state.previous, @f, @s)}</p>
      <p :if={@s.active && !@state.previous}>Previous rule unavailable for comparison.</p>
      <p>
        Draft v{@s.selected.version} · {@s.selected.definition.name} · {@s.selected.definition.aggregation} · {Enum.join(
          @s.selected.definition.surfaces,
          ", "
        )}
      </p>
      <p>{summary(@f)}</p>
      <p>
        {if @s.active,
          do: "The active version moves to history. The current switch stays unchanged.",
          else: "First activation leaves the metric disabled."} No customer values are calculated.
      </p>
      <p :if={@s.dependency}>Table dependencies · {@s.dependency.status}</p>
    </section>
    """
  end

  attr :type, :string, default: "text"
  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true

  defp entry(assigns) do
    ~H"""
    <label class="block min-w-0 text-sm">{@label}<input
      class="input block w-full min-w-0"
      name={@name}
      value={@value}
      type={@type}
    /></label>
    """
  end

  defp action(assigns) do
    ~H"""
    <button
      type="button"
      class="btn btn-sm self-end"
      phx-click="edit_rule"
      phx-value-submission={@s.key}
      phx-value-action={@action}
      phx-target={@target}
    >{render_slot(@inner_block)}</button>
    """
  end

  defp example(assigns) do
    ~H"""
    <div class="grid min-w-0 gap-2 sm:grid-cols-2 lg:grid-cols-3">
      <.entry label="Contract start" name={@prefix<>"[date]"} value={@c["date"]} type="date" />
      <div :for={{k, b} <- Enum.sort(@bindings)} class="min-w-0">
        <label :if={b["unit"] == "boolean"} class="text-sm">
          {Editor.label(@f, k)}
          <select class="select block w-full min-w-0" name={"#{@prefix}[inputs][#{k}]"}>
            <option
              :for={{key, label} <- [{"true", "Yes"}, {"false", "No"}, {"", "Unknown"}]}
              value={key}
              selected={@c["inputs"][k] == key}
            >
              {label}
            </option>
          </select>
        </label>
        <.entry
          :if={b["unit"] != "boolean"}
          label={"#{Editor.label(@f,k)} · #{b["unit"]}"}
          name={"#{@prefix}[inputs][#{k}]"}
          value={@c["inputs"][k]}
        />
      </div>
      <.entry
        :if={assigns[:expected]}
        label={"Expected · #{@f.unit}"}
        name={@prefix<>"[expected]"}
        value={@c["expected"]}
      />
    </div>
    """
  end

  defp position("r"), do: "Result"
  defp position("r" <> path), do: "Input " <> Enum.join(String.graphemes(path), ".")

  defp options(f, n) do
    ops =
      Enum.map(
        Editor.operators(),
        &{&1,
         Map.get(
           %{
             "*" => "Multiply",
             "/" => "Divide",
             "+" => "Add",
             "-" => "Subtract",
             "if" => "If / then / else",
             "min" => "Minimum",
             "max" => "Maximum"
           },
           &1,
           &1
         )}
      )

    fields =
      for {k, s} <- f.sources,
          do: {k, "#{s.name} · #{s.binding["unit"]} · v#{s.binding["version"]}"}

    years = for r <- f.rows, do: {"annual:" <> r["source"], "Yearly · " <> r["source"]}
    opts = [{"constant", "Fixed value"}] ++ ops ++ fields ++ Enum.uniq(years)

    if List.keymember?(opts, n["choice"], 0),
      do: opts,
      else: [{n["choice"], rule_label(f, n)} | opts]
  end

  defp rule_label(_, %{"choice" => "annual:" <> source}), do: "Working days · " <> source
  defp rule_label(f, n), do: Editor.label(f, n["ref"])

  defp rule(f, path) do
    case f.nodes[path] do
      %{"ref" => _} = n ->
        rule_label(f, n)

      %{"choice" => "constant", "value" => v, "unit" => u} ->
        "#{v} #{u}"

      %{"choice" => "if"} ->
        "If #{rule(f, path <> "1")}, use #{rule(f, path <> "2")}, otherwise #{rule(f, path <> "3")}"

      %{"choice" => op} when op in ~w(min max) ->
        "#{op}(#{rule(f, path <> "1")}, #{rule(f, path <> "2")})"

      %{"choice" => op} ->
        "(#{rule(f, path <> "1")} #{Map.get(%{"*" => "×", "/" => "÷"}, op, op)} #{rule(f, path <> "2")})"
    end
  end

  defp changes(old, new, s) do
    differences = [
      {"definition", s.active.definition != s.selected.definition},
      {"rule", old.nodes != new.nodes or old.unit != new.unit or old.version != new.version},
      {"field bindings", Editor.bindings(old) != Editor.bindings(new)},
      {"benchmarks", old.rows != new.rows},
      {"test cases", old.cases != new.cases}
    ]

    case for({label, true} <- differences, do: label) do
      [] -> "No changes to the definition, rule or tests."
      labels -> "Changes to " <> Enum.join(labels, ", ") <> "."
    end
  end

  defp summary(f) do
    years =
      Enum.map(
        f.rows,
        &"#{&1["source"]} #{&1["year"]} v#{&1["version"]} · #{&1["value"]} #{&1["unit"]} (#{&1["from"]} – #{&1["through"]})"
      )

    fields =
      for {k, %{"version" => v, "unit" => u}} <- Editor.bindings(f),
          do: "#{Editor.label(f, k)} · #{u} v#{v}"

    Enum.join(
      [
        "Rule v#{f.version} · #{rule(f, "r")} → #{f.unit}",
        "#{length(f.cases)} cases" | fields ++ years
      ],
      " · "
    )
  end
end
