defmodule Crm.Bookings.Find do
  @moduledoc false
  use Crm.Contracts.Bookings, query: :find_booking
  @impl true
  def find_booking(p, %{actor: actor}) do
    if Crm.Bookings.allowed?(actor, "crm.find_booking") do
      Crm.ReadModels.consistent(fn ->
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
      Crm.ReadModels.consistent(fn ->
        with true <- Crm.Bookings.ready?(),
             %{} = r <- Crm.Bookings.Plans.get(p.benchmark_id),
             do: struct!(Row, r),
             else: (_ -> nil)
      end)
    end
  end
end

defmodule Crm.Bookings.Abv do
  @moduledoc "One consistent snapshot of confirmed orders, metric policy and a single local FX publication."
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
      Crm.ReadModels.consistent(fn -> calculate(actor, id, surface) end)
    else
      :unavailable
    end
  end

  # EHOS invokes each cell through its authorized query. Scope the common inputs
  # strictly to that synchronous page read, never to the lifetime of a LiveView.
  @spec page(struct(), map() | nil, function()) :: term()
  def page(actor, previous, read) do
    Crm.ReadModels.consistent(fn ->
      {context, cut} = inputs(actor)
      changed = changed?(previous, cut)
      used = not changed and previous != nil and previous.fx != nil
      Process.put(__MODULE__, context)
      Process.put({__MODULE__, :fx}, used)

      try do
        result = read.(changed)
        {result, if(Process.get({__MODULE__, :fx}), do: cut, else: %{cut | fx: nil})}
      after
        Process.delete({__MODULE__, :cells})
        Process.delete(__MODULE__)
        Process.delete({__MODULE__, :fx})
      end
    end)
  end

  @spec stale?(struct(), map()) :: boolean()
  def stale?(actor, previous) do
    Crm.ReadModels.consistent(fn -> changed?(previous, elem(inputs(actor), 1)) end)
  end

  defp changed?(nil, _), do: false
  defp changed?(%{fx: nil} = old, new), do: old != %{new | fx: nil}
  defp changed?(old, new), do: old != new

  defp inputs(actor) do
    context = context(actor, "table")
    {digest, ids} = Register.portfolio()
    status = context.status
    metric = context.metric

    cut = %{
      orders: digest,
      date: context.date,
      ready: context.ready,
      metric:
        metric &&
          {metric.metric_id, metric.version, metric.revision, metric.effective_date,
           metric.definition.aggregation},
      reporting: {status.revision, status.currency_code, status.policy_version},
      fx: {status.observation_id, status.publication_date, status.delayed, status.refresh_failed}
    }

    {%{context | ids: ids}, cut}
  end

  defp context(actor, surface) do
    date = DateTime.to_date(EhosContract.Clock.now())
    status = Crm.Reporting.Find.find_reporting_currency(nil, nil)
    table = Tables.get(status.observation_id)
    valid = is_nil(status.observation_id) or verified?(table, status)

    %{
      actor: actor,
      date: date,
      surface: surface,
      ids: nil,
      ready: Bookings.ready?() and Status.ready?() and Crm.Metrics.ready?(),
      metric: policy(actor, surface, date),
      status: status,
      setting_valid: setting_valid?(status),
      table: table,
      publication_valid: valid,
      quotes: if(valid, do: Conversion.quotes(table))
    }
  end

  defp calculate(actor, id, surface) do
    context = Process.get(__MODULE__) || context(actor, surface)
    cached = Process.get({__MODULE__, :cells}, %{})

    if context.actor == actor and surface == context.surface and Map.has_key?(cached, id),
      do: cached[id],
      else: elem(details(context, actor, id, surface), 0)
  end

  @doc "Check the live table binding against the active policy in this page snapshot."
  @spec bound?(struct(), list()) :: boolean()
  def bound?(actor, fields) do
    case Process.get(__MODULE__) do
      %{actor: ^actor, metric: %{metric_id: id, version: v}} ->
        Enum.any?(
          fields,
          &match?(%{abv: true, field_id: "metric:" <> ^id, active_version: ^v}, &1)
        )

      _ ->
        false
    end
  end

  @doc "Retain original lines and reuse each converted company in its cell, footer and group."
  @spec portfolio(struct(), list()) :: {:ok, map(), list()} | :unavailable
  def portfolio(actor, companies) do
    with true <- Bookings.allowed?(actor, "crm.company_abv_totals"),
         %{
           actor: ^actor,
           ready: true,
           setting_valid: true,
           metric: %{definition: %{aggregation: "sum"}}
         } = context <-
           Process.get(__MODULE__) || elem(inputs(actor), 0) do
      contributions(context, companies)
    else
      _ -> :unavailable
    end
  end

  defp contributions(context, companies) do
    results =
      for company <- companies,
          do: {company, details(context, context.actor, company.id, "table")}

    if Process.get(__MODULE__) do
      Process.put(
        {__MODULE__, :cells},
        Map.new(results, fn {company, {cell, _, _}} -> {company.id, cell} end)
      )
    end

    rows = Enum.map(results, &contribution/1)

    if :unavailable in rows,
      do: :unavailable,
      else: {:ok, Map.take(context, [:date, :status]), rows}
  end

  defp contribution({company, {{:ok, row, _pin}, lines, missing}})
       when row.state != :unavailable or missing do
    %{
      group: company.group,
      state: if(missing, do: :incomplete, else: row.state),
      amount: row.total_micros,
      lines: lines,
      missing: missing
    }
  end

  defp contribution(_), do: :unavailable

  defp details(context, actor, id, surface) do
    date = context.date

    with true <- context.actor == actor and context.surface == surface and context.ready,
         {_, version} <- Bookings.company(id),
         %{} = metric <- context.metric do
      row = %Row{
        company_id: id,
        state: :unavailable,
        as_of: date,
        delayed: false,
        refresh_failed: false
      }

      ids = if context.ids, do: Map.get(context.ids, id, []), else: Register.ids(id)
      orders = Enum.map(ids, &order(&1, id, date))

      pin = %{
        actor: actor.subject,
        surface: surface,
        company: id,
        version: version,
        as_of: date,
        metric: {metric.metric_id, metric.version, metric.revision},
        rule: 1
      }

      total(row, pin, context, orders)
    else
      _ -> {:unavailable, [], false}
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

  defp value(%{sealed: nil} = r, _) do
    stream = EhosContract.Key.stream(:opportunity, [r.opportunity_id])

    destroyed =
      Crm.Repo.exists?(
        from e in EhosContract.Event,
          where: e.stream_id == ^stream and e.type == "crm.opportunities.destroyed"
      )

    if destroyed or erased?(r.subject_id), do: :erased, else: :unavailable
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

  defp erased?(id) do
    Crm.Repo.exists?(
      from e in EhosContract.Event,
        where:
          e.type == "ehos_contract.subject_erased" and
            e.payload["subject_type"] == "booking_evidence" and e.payload["subject_id"] == ^id,
        select: true,
        limit: 1
    )
  end

  defp valid_pin?(%{"revision" => 0}), do: true

  defp valid_pin?(p),
    do: Jason.decode!(Jason.encode!(Plans.get(p["benchmark_id"], p["revision"]))) == p

  defp total(row, pin, context, orders) do
    status = context.status
    verified = Enum.filter(orders, &is_tuple/1)
    lines = Enum.flat_map(verified, &elem(&1, 0))

    fx =
      is_binary(status.currency_code) and
        Enum.any?(lines, &(&1.currency_code != status.currency_code))

    if fx and Process.get(__MODULE__) != nil, do: Process.put({__MODULE__, :fx}, true)

    cond do
      :unavailable in orders or not context.setting_valid or
          (fx and not context.publication_valid) ->
        {{:ok, row, pin}, [], false}

      :erased in orders ->
        # A destroyed source cannot supply a cell. Other verified lines still reconcile.
        {{:ok, row, pin}, lines, true}

      true ->
        {state, amount} = converted(lines, context)
        table = if fx, do: context.table
        cell = complete(row, pin, context.metric, verified, status, table, fx, state, amount)
        {cell, lines, false}
    end
  end

  defp converted([], _), do: {:unknown, nil}

  defp converted(lines, %{status: %{policy_version: 1, currency_code: code}, quotes: quotes}) do
    case Conversion.total(lines, code, quotes || %{}) do
      :incomplete -> {:incomplete, nil}
      amount -> {:known, amount}
    end
  end

  defp converted(_, _), do: {:incomplete, nil}

  defp setting_valid?(%{revision: 0}), do: true

  defp setting_valid?(status) do
    Status.historical(status.revision) ==
      Map.take(status, [:revision, :policy_version, :currency_code])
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
