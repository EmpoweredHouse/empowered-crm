defmodule Crm.Bookings do
  @moduledoc "Direct, unrestricted access to the register and reviewed source pairs."
  import Ecto.Query
  alias Crm.{Authorizer, ReadModels, Repo}
  alias Crm.Bookings.{Register, Terms, Plans}
  @directory ~w(crm.list_companies crm.find_company crm.list_opportunities crm.find_opportunity)
  @edit @directory ++ ~w(crm.edit_opportunity crm.find_booking)
  @days "crm.find_booking_day_benchmark"
  @writes ~w(crm.confirm_booking crm.correct_booking crm.withdraw_booking crm.set_booking_day_benchmark)
  @reads ~w(crm.find_booking crm.find_booking_day_benchmark crm.find_company_abv)
  @spec writes() :: [binary()]
  def writes, do: @writes
  @spec reads() :: [binary()]
  def reads, do: @reads
  defp grants("crm.find_booking"), do: @directory

  defp grants("crm.find_company_abv"),
    do:
      @directory ++
        ~w(crm.list_metrics crm.find_metric crm.find_booking crm.find_booking_day_benchmark crm.find_reporting_currency)

  defp grants(@days), do: []
  defp grants("crm.set_booking_day_benchmark"), do: [@days]
  defp grants("crm.withdraw_booking"), do: @edit
  defp grants(_), do: [@days | @edit]

  @spec allowed?(struct(), binary()) :: boolean()
  def allowed?(actor, name) do
    names = [name | grants(name)]

    Enum.all?(names, &Authorizer.direct?(actor, &1)) and
      ("crm.edit_opportunity" not in names or
         Authorizer.permits?(
           actor,
           Crm.Contracts.Opportunities,
           "opportunity_id",
           ["crm.edit_opportunity"],
           :command
         ))
  end

  @spec locked(function()) :: term()
  def locked(fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        :ok = EhosContract.Store.lock(Repo)
        fun.()
      end)

    result
  end

  @spec cut() :: tuple()
  def cut,
    do:
      {Repo.aggregate(EhosContract.Event, :max, :position),
       DateTime.to_date(EhosContract.Clock.now()), Crm.Reporting.Refresh.failed?(),
       Crm.Reporting.Calendar.expected(EhosContract.Clock.now())}

  @spec ready?() :: boolean()
  def ready? do
    names =
      ~w(crm.bookings:read_model:booking_register crm.bookings:read_model:booking_day_benchmarks crm.companies:read_model:companies crm.opportunities:read_model:opportunities)

    not Repo.exists?(
      from s in EhosContract.SubscriptionRecord, where: s.name in ^names and s.status != "running"
    )
  end

  @spec company(binary()) :: {struct(), integer()} | nil
  def company(id), do: source(:company, id, Crm.Companies.CompaniesTable.table())

  defp source(kind, id, table) do
    stream = EhosContract.Key.stream(kind, [id])
    events = from e in EhosContract.Event, where: e.stream_id == ^stream

    with %{deleted_at: nil} = r <- ReadModels.get(table, id),
         n when is_integer(n) <- Repo.aggregate(events, :max, :stream_version),
         true <- live?(events, kind, r),
         do: {r, n},
         else: (_ -> nil)
  end

  defp live?(events, kind, r) do
    lifecycle =
      Repo.one(
        from e in events,
          where:
            e.type in ^~w(crm.companies.deleted crm.companies.restored crm.companies.destroyed crm.opportunities.deleted crm.opportunities.restored crm.opportunities.destroyed),
          order_by: [desc: e.position],
          limit: 1,
          select: e.type
      )

    (is_nil(lifecycle) or String.ends_with?(lifecycle, ".restored")) and
      (kind == :company or linked?(events, r))
  end

  defp linked?(events, r) do
    latest =
      Repo.one(
        from e in events,
          where: e.type in ["crm.opportunities.created", "crm.opportunities.details_changed"],
          order_by: [desc: e.position],
          limit: 1,
          select: e.payload
      )

    latest && latest["company_id"] == r.company_id
  end

  @spec pair(map() | nil) :: map() | nil
  def pair(%{company_id: cid, opportunity_id: oid}) do
    with {_, cv} <- company(cid),
         {o, ov} <- source(:opportunity, oid, Crm.Opportunities.OpportunitiesTable.table()) do
      %{company_version: cv, opportunity_version: ov, linked: o.company_id == cid}
    end
  end

  def pair(_), do: nil

  @spec facts(struct(), atom(), map()) :: map()
  def facts(actor, name, c) do
    :ok = EhosContract.Store.lock(Repo)
    head = Register.head(c.booking_id)
    current = pair(c)
    prior = pair(head)

    valid =
      ready?() and allowed?(actor, "crm.#{name}") and current != nil and
        (name == :withdraw_booking or current.linked) and
        (name == :confirm_booking or (prior != nil and is_map(Register.evidence(head))))

    base = %{
      source_valid: valid,
      company_version: current[:company_version] || 0,
      opportunity_version: current[:opportunity_version] || 0
    }

    supply(name, c, base, prior)
  end

  defp supply(:withdraw_booking, _, base, _), do: base

  defp supply(:correct_booking, c, base, prior),
    do:
      Map.merge(supply(:confirm_booking, c, base, prior), %{
        prior_company_version: prior[:company_version] || 0,
        prior_opportunity_version: prior[:opportunity_version] || 0
      })

  defp supply(:confirm_booking, c, base, _) do
    {valid, current, raw} = prepare(c, Terms.parse(c.lines_json))

    Map.merge(base, %{
      terms_valid: valid,
      benchmark_current: current,
      evidence_json: raw,
      subject_id: Ecto.UUID.generate(),
      business_date: DateTime.to_date(EhosContract.Clock.now()),
      rule_version: 1
    })
  end

  defp prepare(_, :invalid), do: {false, false, "{}"}

  defp prepare(c, {:ok, lines}) do
    daily =
      for %{"basis" => "daily"} = l <- lines,
          do: {String.slice(l["starts_on"], 0, 4), l["benchmark_revision"]}

    pins =
      for year <- Enum.uniq(Enum.map(daily, &elem(&1, 0))),
          into: %{},
          do: {year, Plans.get(year) || %{benchmark_id: year, revision: 0}}

    current = Enum.all?(daily, fn {year, n} -> match?(%{revision: ^n}, pins[year]) end)

    {true, current,
     Jason.encode!(%{
       lines: lines,
       effective_date: c.effective_date,
       lines_json: c.lines_json,
       benchmark_pins: Map.values(pins)
     })}
  end

  @spec find(binary()) :: map() | nil
  def find(id) do
    with true <- ready?(),
         %{} = r <- Register.head(id),
         %{} = versions <- pair(r),
         %{} = details <- details(r) do
      Map.take(r, [:booking_id, :revision, :company_id, :opportunity_id])
      |> Map.merge(Map.delete(versions, :linked))
      |> Map.merge(details)
    else
      _ -> nil
    end
  end

  defp details(%{subject_id: nil}), do: %{status: :withdrawn}

  defp details(r) do
    with %{} = data <- Register.evidence(r) do
      %{
        status: :confirmed,
        effective_date: Date.from_iso8601!(data["effective_date"]),
        lines_json: data["lines_json"],
        benchmark_pins_json: Jason.encode!(data["benchmark_pins"])
      }
    end
  end

  @spec matches?(binary(), binary(), map()) :: boolean()
  def matches?(id, name, params) do
    locked(fn ->
      with true <- ready?(),
           %{} = row <-
             Repo.one(
               from(e in EhosContract.Event,
                 where: e.command_id == ^id and e.contract == "crm.bookings"
               ),
               log: false
             ),
           e = EhosContract.Consumer.decode!(row),
           true <- retryable?(e),
           expected = original(name, e),
           do: expected === params,
           else: (_ -> false)
    end)
  end

  defp retryable?(%{benchmark_id: _}), do: true

  defp retryable?(e) do
    current = Register.head(e.booking_id)

    pair(e) != nil and pair(current) != nil and
      (is_nil(current.subject_id) or is_map(Register.evidence(current))) and prior_live?(e)
  end

  defp prior_live?(%{prior_company_version: _, previous_revision: n, booking_id: id}) do
    stream = EhosContract.Key.stream(:booking, [id])

    prior =
      Repo.one!(
        from(e in EhosContract.Event, where: e.stream_id == ^stream and e.stream_version == ^n),
        log: false
      )

    pair(%{
      company_id: prior.payload["company_id"],
      opportunity_id: prior.payload["opportunity_id"]
    }) != nil
  end

  defp prior_live?(_), do: true

  defp original("crm.set_booking_day_benchmark", e),
    do: %{
      "benchmark_id" => e.benchmark_id,
      "expected_revision" => e.revision - 1,
      "annual_days" => e.annual_days,
      "source_code" => e.source_code,
      "confirmed" => true
    }

  defp original(name, e) do
    base = %{
      "booking_id" => e.booking_id,
      "expected_revision" => e.revision - 1,
      "company_id" => e.company_id,
      "opportunity_id" => e.opportunity_id,
      "expected_company_version" => e.company_version,
      "expected_opportunity_version" => e.opportunity_version,
      "confirmed" => true
    }

    extra(name, e, base)
  end

  defp extra("crm.withdraw_booking", e, base), do: Map.put(base, "reason", to_string(e.reason))
  defp extra(_, %{evidence_json: raw}, _) when not is_binary(raw), do: nil

  defp extra("crm.correct_booking", e, base),
    do:
      Map.merge(extra("crm.confirm_booking", e, base), %{
        "reason" => to_string(e.reason),
        "expected_prior_company_version" => e.prior_company_version,
        "expected_prior_opportunity_version" => e.prior_opportunity_version
      })

  defp extra("crm.confirm_booking", e, base),
    do: Map.merge(base, Map.take(Jason.decode!(e.evidence_json), ~w(effective_date lines_json)))
end
