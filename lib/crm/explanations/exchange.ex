defmodule Crm.Explanations.Exchange do
  @moduledoc "Resolve the setting and last publication independently by committed position."
  alias Crm.Reporting.{Conversion, Refresh, Status, Tables}
  alias Crm.Explanations.History
  import Ecto.Query
  @spec calculate(list(), integer(), DateTime.t(), list() | nil) :: tuple()
  def calculate(lines, pos, time, flags) do
    true = Status.ready?()
    settings = History.stream(:reporting_setting, "organization")
    status = Status.current()
    true = setting(settings) == Map.take(status, [:revision, :policy_version, :currency_code])
    choice = setting(History.prefix(settings, pos))
    code = choice.currency_code
    fx = is_binary(code) and Enum.any?(lines, &(&1.currency_code != code))
    table = if fx, do: publication(pos, status)
    quotes = Conversion.quotes(table)
    [delayed, failed] = flags || warnings(fx, table, time)
    {state, total} = outcome(Conversion.total(lines, code, quotes))

    fields = %{
      reporting_revision: choice.revision,
      policy_version: choice.policy_version,
      currency_code: code,
      state: state,
      total_micros: total,
      delayed: delayed,
      refresh_failed: failed,
      observation_id: table && table.observation_id,
      publication_date: table && table.publication_date,
      digest: table && table.digest,
      format_version: table && table.format_version
    }

    {fields, Enum.map(lines, &convert(&1, code, quotes, table)), [delayed, failed]}
  end

  defp setting([]), do: %{revision: 0, policy_version: nil, currency_code: nil}

  defp setting(events) do
    e = List.last(events)
    %{revision: n, policy_version: 1} = s = Status.historical(e.stream_version)

    true =
      n == e.payload["revision"] and s.currency_code == e.payload["currency_code"] and
        e.payload["policy_version"] == 1

    s
  end

  defp publication(pos, status) do
    events =
      Crm.Repo.all(
        from(e in EhosContract.Event,
          where: e.type == "crm.reporting_currency.ecb_reference_rates_observed",
          order_by: e.position
        ),
        log: false,
        telemetry_event: nil
      )

    last = List.last(events)
    true = (last && last.payload["observation_id"]) == status.observation_id

    true =
      (last && Date.from_iso8601!(last.payload["publication_date"])) == status.publication_date

    events |> History.prefix(pos) |> Enum.take(-2) |> Enum.reduce(nil, &check/2)
  end

  defp check(e, previous) do
    %{format_version: 1} = t = Tables.get(e.payload["observation_id"])
    decoded = EhosContract.Consumer.decode!(e)
    true = Map.take(decoded, Map.keys(t)) == t and e.stream_version == 1

    true =
      Crm.Metrics.Package.digest(
        Date.to_iso8601(t.publication_date) <> "\n" <> t.canonical_quotes
      ) == t.digest

    if previous do
      expected = if previous.publication_date == t.publication_date, do: previous.observation_id
      true = t.corrects_id == expected
    end

    t
  end

  defp warnings(false, _, _), do: [false, false]

  defp warnings(true, t, time),
    do: [
      is_nil(t) or Date.before?(t.publication_date, Crm.Reporting.Calendar.expected(time)),
      Refresh.failed?()
    ]

  defp outcome(:empty), do: {:unknown, nil}
  defp outcome(:incomplete), do: {:incomplete, nil}
  defp outcome(total), do: {:known, total}

  defp convert(l, code, quotes, table) do
    result = Conversion.compute(l, code, quotes)
    fx = l.currency_code != code

    Map.merge(l, %{
      amount_micros: if(is_integer(l.amount_micros), do: l.amount_micros),
      source_quote: if(fx, do: quotes[l.currency_code]),
      target_quote: if(fx, do: quotes[code]),
      quote_scale: 1_000_000_000_000,
      rounding: "half_even",
      corrects_id: table && table.corrects_id,
      outcome: if(is_integer(result), do: :known, else: result),
      converted_micros: if(is_integer(result), do: result)
    })
  end
end
