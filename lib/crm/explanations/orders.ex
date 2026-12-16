defmodule Crm.Explanations.Orders do
  @moduledoc "Reconstruct global order ownership before selecting a company's eligible lines."
  import Ecto.Query
  alias Crm.{Bookings, Repo}
  alias Crm.Bookings.{Terms, Plans, Register}
  alias Crm.Explanations.{History, Exchange}
  alias EhosContract.Event
  @opts [log: false, telemetry_event: nil]

  @spec metric(map()) :: binary()
  def metric(_),
    do:
      Repo.one!(
        from(m in "metrics",
          where: m.reserved_key == "abv" and m.record_kind == "company",
          select: m.metric_id
        ),
        @opts
      )

  @spec build(struct(), map(), map(), map(), integer(), integer(), term()) :: tuple()
  def build(_, p, current, original, pos, _, flags) do
    for m <- [current, original] do
      %{"key" => "abv", "mode" => "manual", "output_type" => "money", "record_kind" => "company"} =
        m.definition
    end

    true = Bookings.ready?()
    {_, _} = Bookings.company(p.company_id)
    record = History.record(:company, p.company_id, pos)
    date = DateTime.to_date(original.fields.as_of)
    selected = Register.at(pos, p.company_id)
    orders = for r <- selected, not is_nil(r.subject_id), do: order(r, pos, date)

    lines =
      Enum.flat_map(orders, &elem(&1, 0))
      |> Enum.sort_by(&{&1.booking_id, &1.revision, &1.line_id})

    {fx, converted, bits} = Exchange.calculate(lines, pos, original.fields.as_of, flags)

    proof =
      {record.version, original.history, Enum.map(selected, &Map.drop(&1, [:sealed])),
       Enum.map(orders, &elem(&1, 1))}

    {Map.put(fx, :rule_version, 1), converted, proof, bits}
  end

  defp order(r, pos, date) do
    %{linked: true} = Bookings.pair(r)
    head = Register.head(r.booking_id)
    %{linked: true} = Bookings.pair(head)
    true = is_nil(head.subject_id) or is_map(Register.evidence(head))
    source = History.record(:opportunity, r.opportunity_id, pos)

    linked =
      Enum.find(
        Enum.reverse(source.events),
        &String.ends_with?(&1.type, [".created", ".details_changed"])
      )

    true = linked.payload["company_id"] == r.company_id
    event = Repo.one!(from(e in Event, where: e.position == ^r.position), @opts)
    %{evidence_json: raw, rule_version: 1} = e = EhosContract.Consumer.decode!(event)

    %{"lines" => lines, "benchmark_pins" => pins, "effective_date" => effective} =
      data = Register.evidence(r)

    true = data == Jason.decode!(raw)
    {:ok, ^lines} = Terms.parse(data["lines_json"])
    true = not Date.after?(Date.from_iso8601!(effective), date)
    benchmarks = Map.new(pins, fn pin -> {pin["benchmark_id"], verify(pin, r.position)} end)
    days = Map.new(benchmarks, fn {year, pin} -> {year, pin["annual_days"]} end)
    items = Enum.map(lines, &line(&1, e, source.version, effective, benchmarks, days))
    {items, {r.position, source.version, data}}
  end

  defp verify(%{"benchmark_id" => id, "revision" => n} = pin, pos) do
    events = History.stream(:booking_day_benchmark, id) |> History.prefix(pos)
    true = length(events) == n
    true = n == 0 or Jason.decode!(Jason.encode!(Plans.get(id, n))) == pin
    pin
  end

  defp line(l, e, version, effective, benchmarks, days) do
    pin = if l["basis"] == "daily", do: Map.fetch!(benchmarks, String.slice(l["starts_on"], 0, 4))
    true = is_nil(pin) or pin["revision"] == l["benchmark_revision"]

    %{
      booking_id: e.booking_id,
      revision: e.revision,
      company_id: e.company_id,
      opportunity_id: e.opportunity_id,
      company_version: e.company_version,
      opportunity_version: e.opportunity_version,
      linked_version: version,
      line_id: l["line_id"],
      kind: l["kind"],
      starts_on: l["starts_on"],
      effective_date: effective,
      basis: l["basis"],
      term: l["term"],
      months: l["months"],
      applied_months: min(l["months"] || 12, 12),
      benchmark: pin,
      rate_micros: l["amount_micros"],
      currency_code: l["currency_code"],
      amount_micros: Terms.amount(l, days)
    }
  end
end
