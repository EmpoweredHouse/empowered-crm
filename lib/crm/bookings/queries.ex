defmodule Crm.Bookings.Find do
  @moduledoc false
  use Crm.Contracts.Bookings, query: :find_booking
  @impl true
  def find_booking(p, %{actor: actor}) do
    if Crm.Bookings.allowed?(actor, "crm.find_booking") do
      Crm.Bookings.locked(fn ->
        with %{} = r <- Crm.Bookings.find(p.booking_id), do: struct!(Row, r)
      end)
    end
  end
end

defmodule Crm.Bookings.FindPlan do
  @moduledoc false
  use Crm.Contracts.Bookings, query: :find_booking_day_benchmark
  @impl true
  def find_booking_day_benchmark(p, %{actor: actor}) do
    if Crm.Bookings.allowed?(actor, "crm.find_booking_day_benchmark") do
      Crm.Bookings.locked(fn ->
        with true <- Crm.Bookings.ready?(),
             %{} = r <- Crm.Bookings.Plans.get(p.benchmark_id),
             do: struct!(Row, r),
             else: (_ -> nil)
      end)
    end
  end
end

defmodule Crm.Bookings.Abv do
  @moduledoc "One locked cut of confirmed orders, metric policy and a single local FX publication."
  use Crm.Contracts.Bookings, query: :find_company_abv
  alias Crm.Bookings
  alias Crm.Bookings.{Plans, Register, Terms}
  alias Crm.Reporting.{Conversion, Status, Tables}
  import Ecto.Query

  @impl true
  def find_company_abv(p, %{actor: actor}) do
    with {:ok, row, _pin} <- snapshot(actor, p.company_id, p.surface), do: row, else: (_ -> nil)
  end

  @spec snapshot(struct(), binary(), binary()) :: {:ok, struct(), map()} | :unavailable
  def snapshot(actor, id, surface) do
    if Bookings.allowed?(actor, "crm.find_company_abv") and surface in ["detail", "table"] do
      Bookings.locked(fn -> calculate(actor, id, surface) end)
    else
      :unavailable
    end
  end

  defp calculate(actor, id, surface) do
    date = DateTime.to_date(EhosContract.Clock.now())

    with true <- Bookings.ready?() and Status.ready?() and Crm.Metrics.ready?(),
         {_, version} <- Bookings.company(id),
         %{} = metric <- policy(actor, surface, date) do
      row = %Row{
        company_id: id,
        state: :unavailable,
        as_of: date,
        delayed: false,
        refresh_failed: false
      }

      orders = Enum.map(Register.ids(id), &order(&1, id, date))

      pin = %{
        actor: actor.subject,
        surface: surface,
        company: id,
        version: version,
        as_of: date,
        position: Crm.Repo.aggregate(EhosContract.Event, :max, :position),
        metric: {metric.metric_id, metric.version, metric.revision},
        rule: 1
      }

      if :unavailable in orders,
        do: {:ok, row, pin},
        else: total(row, pin, metric, Enum.reject(orders, &is_nil/1))
    else
      _ -> :unavailable
    end
  end

  defp policy(actor, surface, date) do
    id =
      Crm.Repo.one(
        from m in "metrics",
          where: m.reserved_key == "abv" and m.record_kind == "company",
          select: m.metric_id
      )

    with true <- is_binary(id),
         %{
           enabled: true,
           definition: %{
             key: "abv",
             mode: :manual,
             output_type: :money,
             record_kind: :company,
             read_scope: "explicit_grants",
             surfaces: surfaces
           }
         } = m <-
           Crm.Metrics.find(
             actor,
             id,
             nil,
             Crm.Contracts.OrganizationMetrics.ReadModels.MetricHistory.Row
           ),
         true <- surface in surfaces and not Date.after?(m.effective_date, date),
         do: m,
         else: (_ -> nil)
  end

  defp order(key, id, date) do
    case Register.head(key) do
      nil -> :unavailable
      %{company_id: company} when company != id -> nil
      %{subject_id: nil} -> nil
      r -> value(r, date)
    end
  end

  defp value(r, date) do
    with %{linked: true} = versions <- Bookings.pair(r),
         %{"lines" => lines, "benchmark_pins" => pins, "effective_date" => effective} <-
           Register.evidence(r),
         true <- not Date.after?(Date.from_iso8601!(effective), date),
         true <- Enum.all?(pins, &valid_pin?/1) do
      days = Map.new(pins, &{&1["benchmark_id"], &1["annual_days"]})

      amounts =
        Enum.map(
          lines,
          &%{amount_micros: Terms.amount(&1, days), currency_code: &1["currency_code"]}
        )

      {amounts,
       {r.booking_id, r.revision, r.position, r.opportunity_id, versions,
        Enum.map(pins, &{&1["benchmark_id"], &1["revision"]})}}
    else
      _ -> :unavailable
    end
  end

  defp valid_pin?(%{"revision" => 0}), do: true

  defp valid_pin?(p),
    do: Jason.decode!(Jason.encode!(Plans.get(p["benchmark_id"], p["revision"]))) == p

  defp total(row, pin, m, orders) do
    status = Crm.Reporting.Find.find_reporting_currency(nil, nil)
    lines = Enum.flat_map(orders, &elem(&1, 0))

    fx =
      is_binary(status.currency_code) and
        Enum.any?(lines, &(&1.currency_code != status.currency_code))

    table = if fx, do: Tables.get(status.observation_id)

    result =
      cond do
        not consistent?(status, table, fx) -> :unavailable
        lines == [] -> :empty
        status.policy_version != 1 -> :incomplete
        true -> Conversion.total(lines, status.currency_code, Conversion.quotes(table))
      end

    {state, amount} =
      case result do
        :unavailable -> {:unavailable, nil}
        :empty -> {:unknown, nil}
        :incomplete -> {:incomplete, nil}
        n -> {:known, n}
      end

    if state == :unavailable do
      {:ok, row, pin}
    else
      complete(row, pin, m, orders, status, table, fx, state, amount)
    end
  end

  defp consistent?(status, table, fx) do
    setting = Status.historical(status.revision)

    (status.revision == 0 or
       setting == Map.take(status, [:revision, :policy_version, :currency_code])) and
      (not fx or is_nil(status.observation_id) or verified?(table, status))
  end

  defp verified?(nil, _), do: false

  defp verified?(t, s) do
    digest =
      :crypto.hash(:sha256, Date.to_iso8601(t.publication_date) <> "\n" <> t.canonical_quotes)
      |> Base.encode16(case: :lower)

    t.format_version == 1 and t.digest == digest and t.publication_date == s.publication_date and
      t.observation_id == s.observation_id
  end

  defp complete(row, pin, m, orders, status, table, fx, state, amount) do
    cut =
      Map.merge(pin, %{
        orders: Enum.map(orders, &elem(&1, 1)),
        reporting: status.revision,
        policy: status.policy_version,
        observation: table && {table.observation_id, table.digest, table.publication_date},
        delayed: fx and status.delayed,
        failed: fx and status.refresh_failed
      })

    {:ok,
     %{
       row
       | state: state,
         total_micros: amount,
         metric_id: m.metric_id,
         metric_version: m.version,
         reporting_revision: status.revision,
         currency_code: status.currency_code,
         publication_date: table && table.publication_date,
         delayed: cut.delayed,
         refresh_failed: cut.failed
     }, cut}
  end
end
