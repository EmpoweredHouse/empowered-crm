defmodule CrmWeb.CalculationEvidence do
  @moduledoc "Presentation of a single verified calculation, including its original operands."
  use CrmWeb, :html
  alias Crm.Metrics.Formula.Quantity

  @spec result(map()) :: Phoenix.LiveView.Rendered.t()
  def result(assigns) do
    ~H"""
    <div id={@id} class="space-y-2 text-xs leading-relaxed tabular-nums">
      <p role="status">
        {if @history, do: "Historical snapshot", else: "Current result"} · {stamp(@row.as_of)}
        <strong class="block text-base">{answer(@row)}</strong>
      </p>
      <p>
        Metric v{@row.metric_version} · revision {@row.metric_revision} · effective {@row.effective_date}
      </p>
      <p>Reference expires {stamp(@row.expires_at)}</p>
      <.details row={@row} />
    </div>
    """
  end

  defp stamp(t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M:%S UTC")
  defp answer(%{state: :known, total_micros: n, currency_code: code}), do: quantity(n, code)
  defp answer(%{state: :known, value: v, unit: u}), do: quantity(v, u)
  defp answer(%{state: :incomplete}), do: "Incomplete · full total withheld"
  defp answer(%{state: :calculation_error}), do: "Calculation error · no result"
  defp answer(%{state: :unknown, unit: u}), do: "Unknown · missing input (#{u})"
  defp answer(%{state: :unknown}), do: "Unknown · no eligible orders"

  defp quantity(nil, _), do: "Unavailable"
  defp quantity(v, "boolean"), do: to_string(v)
  defp quantity(v, u), do: Quantity.editable(u, to_string(v)) <> " " <> u

  defp details(%{row: %{lines_json: json}} = assigns) do
    %{"format" => 1, "lines" => lines} = Jason.decode!(json)
    assigns = assign(assigns, :lines, lines)

    ~H"""
    <p>
      Booking rule v{@row.rule_version} · reporting currency {@row.currency_code || "not set"} · revision {@row.reporting_revision}
      <span :if={@row.policy_version}> · policy v{@row.policy_version}</span>
    </p>
    <p :if={@row.delayed} class="font-semibold">ECB rates delayed or missing.</p>
    <p :if={@row.refresh_failed} class="font-semibold">The last rate refresh failed.</p>
    <p :if={@row.observation_id}>
      ECB publication {@row.publication_date} · format v{@row.format_version} · observation {@row.observation_id}
    </p>
    <p :if={@lines != []}>All eligible lines across pages contribute to the total.</p>
    <article :for={l <- @lines} class="space-y-1 border-t py-2">
      <h5 class="font-semibold">
        Order {l["booking_id"]} · revision {l["revision"]} · line {l["line_id"]}
      </h5>
      <p>
        {if l["kind"] == "fixed_project", do: "Fixed project", else: "T&A position"} · effective {l[
          "effective_date"
        ]} · starts {l["starts_on"]}
      </p>
      <p>
        Opportunity {l["opportunity_id"]} v{l["opportunity_version"]} · company v{l["company_version"]} · linked v{l[
          "linked_version"
        ]}
      </p>
      <p>{if l["months"], do: "#{l["months"]} months", else: "Indefinite"} · {l["basis"]} rate</p>
      <p :if={l["benchmark"]}>
        Annual plan {l["benchmark"]["benchmark_id"]} · revision {l["benchmark"]["revision"]} · {l[
          "benchmark"
        ]["source_code"]} · {l["benchmark"]["annual_days"] || "Missing"} days
      </p>
      <p>
        {quantity(l["rate_micros"], l["currency_code"])} × {l["applied_months"]} months
        <span :if={l["benchmark"]}>× {l["benchmark"]["annual_days"] || "unknown"} days ÷ 12</span>
        = {quantity(l["amount_micros"], l["currency_code"])}
      </p>
      <p :if={l["source_quote"] && l["target_quote"]}>
        × {rate(l, "target_quote")} {@row.currency_code}/EUR ÷ {rate(l, "source_quote")} {l[
          "currency_code"
        ]}/EUR
        = {quantity(l["converted_micros"], @row.currency_code)} · rounded to nearest millionth, ties to even
      </p>
      <p :if={l["corrects_id"]}>Corrects ECB observation {l["corrects_id"]}</p>
      <p :if={l["outcome"] != "known"} class="font-semibold">{reason(l["outcome"])}</p>
    </article>
    """
  end

  defp details(%{row: row} = assigns) do
    %{"format" => 1, "inputs" => inputs} = Jason.decode!(row.inputs_json)

    %{"format" => 1, "steps" => steps, "activation_revision" => activation} =
      Jason.decode!(row.steps_json)

    assigns = assign(assigns, inputs: inputs, steps: steps, activation: activation)

    ~H"""
    <p>
      Expression v{@row.expression_version} · evaluator v{@row.evaluator_version} · activated at revision {@activation}
    </p>
    <h5 class="font-semibold">Source fields</h5>
    <article :for={i <- @inputs} class="border-t py-2">
      <p><strong>{i["name"]}</strong> · {input_value(i)}</p>
      <p>
        Field {i["field_id"]} · v{i["field_version"]} · {i["definition_at"]} · bound v{i[
          "binding_version"
        ]}
      </p>
      <p>
        Record lifecycle {i["lifecycle_revision"]} · value revision {i["revision"]}
        <span :if={i["value_at"]}> · {i["value_at"]} · field v{i["value_field_version"]} · lifecycle {i[
          "value_lifecycle_revision"
        ]}</span>
      </p>
    </article>
    <h5 class="font-semibold">Calculation</h5>
    <p>Exact steps use millionths for money. Only evaluated branches appear.</p>
    <ol class="list-decimal space-y-1 pl-4">
      <li :for={s <- @steps}>{step(s)}</li>
    </ol>
    """
  end

  defp input_value(%{"state" => "set", "value" => v, "unit" => u}), do: quantity(v, u)
  defp input_value(%{"state" => "never", "unit" => u}), do: "Never set · #{u}"
  defp input_value(%{"state" => "cleared", "unit" => u}), do: "Cleared · #{u}"
  defp input_value(i), do: "Unused branch · " <> i["unit"]

  defp step(%{"ref" => ref}), do: "Use " <> ref
  defp step(%{"unit" => u, "value" => v}), do: quantity(v, u)
  defp step(%{"op" => "if", "condition" => c}), do: "Condition is " <> exact(c)

  defp step(%{"op" => op, "left" => a, "right" => b, "result" => v}) do
    symbol = Map.get(%{"*" => "×", "/" => "÷"}, op, op)
    "#{exact(a)} #{symbol} #{exact(b)} = #{exact(v)}"
  end

  defp exact(%{"numerator" => n, "denominator" => "1"}), do: n
  defp exact(%{"numerator" => n, "denominator" => d}), do: "(#{n}/#{d})"
  defp exact("calculation_error"), do: "calculation error"
  defp exact(v), do: to_string(v)
  defp rate(l, key), do: Decimal.div(l[key], l["quote_scale"]) |> Decimal.to_string(:normal)
  defp reason("missing_amount"), do: "Missing plan or amount cannot be represented exactly."
  defp reason("missing_quote"), do: "Required exchange rate missing."
  defp reason("unsupported"), do: "Reporting currency missing or currency unsupported."
  defp reason("overflow"), do: "Amount exceeds the supported range."
end
