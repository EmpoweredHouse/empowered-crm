defmodule Crm.Bookings.Register do
  @moduledoc "Revision ownership survives withdrawal, projection rebuild and key erasure."
  use Crm.Contracts.Bookings, read_model: :booking_register
  import Ecto.Query
  alias EhosContract.{Event, Personal}
  alias Crm.Repo
  @opts [log: false, telemetry_event: nil]
  @table "booking_register"
  @fields ~w(booking_id revision company_id opportunity_id)a
  @impl true
  def booking_confirmed(e), do: record(e)
  @impl true
  def booking_corrected(e), do: record(e)
  @impl true
  def booking_withdrawn(e), do: record(e)
  # Link and trash state are read from the same source snapshot on every disclosure.
  @impl true
  def company_deleted(_), do: :ok
  @impl true
  def company_restored(_), do: :ok
  @impl true
  def opportunity_deleted(_), do: :ok
  @impl true
  def opportunity_restored(_), do: :ok
  @impl true
  def opportunity_details_changed(_), do: :ok
  @impl true
  def company_destroyed(e), do: discard(:company_id, e.company_id)
  @impl true
  def opportunity_destroyed(e), do: discard(:opportunity_id, e.opportunity_id)
  @impl true
  def forget(:booking_evidence, id), do: discard(:subject_id, id)
  @impl true
  def reset do
    Repo.delete_all(@table)
    :ok
  end

  defp discard(key, id) do
    Repo.update_all(from(r in @table, where: field(r, ^key) == ^id), [set: [sealed: nil]], @opts)
    :ok
  end

  defp record(e) do
    row =
      Map.merge(Map.take(e, @fields), %{
        position: e.__meta__.position,
        subject_id: Map.get(e, :subject_id),
        sealed: seal(e)
      })

    Repo.insert_all(@table, [row], @opts)
    :ok
  end

  defp path(e), do: "#{e.booking_id}.#{e.revision}"

  defp seal(%{evidence_json: raw, subject_id: id} = e) when is_binary(raw) do
    sub = {:booking_evidence, id}
    keys = Personal.for_reading(Repo, [sub])
    {{name, ^id, v}, key} = Enum.max_by(keys, fn {{_, _, v}, _} -> v end)
    Personal.sealer(%{{name, id} => {v, key}}, @table).(path(e), sub, raw)
  end

  defp seal(_), do: nil

  @spec evidence(map()) :: map() | nil
  def evidence(%{subject_id: id, sealed: sealed} = r) when is_map(sealed) do
    sub = {:booking_evidence, id}
    keys = Personal.for_reading(Repo, [sub])

    with {:ok, raw} when is_binary(raw) <- Personal.opener(keys, @table).(path(r), sub, sealed),
         {:ok, data} <- Jason.decode(raw),
         do: data,
         else: (_ -> nil)
  rescue
    ArgumentError -> nil
  end

  def evidence(_), do: nil

  @doc "Check registered revisions against the complete ordered booking prefix before selecting owners."
  @spec at(integer(), binary()) :: list()
  def at(pos, company) do
    events =
      Repo.all(
        from(e in Event,
          where:
            e.contract == "crm.bookings" and not is_nil(e.payload["booking_id"]) and
              e.position <= ^pos,
          order_by: e.position,
          select:
            {e.position, e.stream_version, fragment("? - 'evidence_json'", e.payload),
             e.stream_id}
        ),
        @opts
      )

    fields = [:position, :subject_id | @fields]

    rows =
      Repo.all(
        from(r in @table,
          where: r.position <= ^pos,
          order_by: r.position,
          select: map(r, ^fields)
        ),
        @opts
      )

    true = length(events) == length(rows)

    positions =
      Enum.zip(events, rows)
      |> Enum.reduce(%{}, fn {{p, n, data, key}, r}, acc ->
        id = r.booking_id

        true =
          key == EhosContract.Key.stream(:booking, [id]) and
            n == Map.get(acc, id, %{revision: 0}).revision + 1

        ^r = reconcile(r, {p, n, data})
        Map.put(acc, id, r)
      end)
      |> Map.values()
      |> Enum.filter(&(&1.company_id == company))
      |> Enum.map(& &1.position)

    columns = [:sealed | fields]

    Repo.all(
      from(r in @table,
        where: r.position in ^positions,
        order_by: r.booking_id,
        select: map(r, ^columns)
      ),
      @opts
    )
  end

  @spec head(binary()) :: map() | nil
  def head(id) do
    row =
      Repo.one(
        from(r in @table,
          where: r.booking_id == ^id,
          order_by: [desc: r.revision],
          limit: 1,
          select:
            map(r, [
              :booking_id,
              :revision,
              :position,
              :company_id,
              :opportunity_id,
              :subject_id,
              :sealed
            ])
        ),
        @opts
      )

    stream = EhosContract.Key.stream(:booking, [id])

    event =
      Repo.one(
        from(e in Event,
          where: e.stream_id == ^stream and e.contract == "crm.bookings",
          order_by: [desc: e.stream_version],
          limit: 1,
          select: {e.position, e.stream_version, e.payload}
        ),
        @opts
      )

    reconcile(row, event)
  end

  defp reconcile(%{position: p, revision: n} = r, {p, n, d}) do
    if (is_nil(r.subject_id) or d["rule_version"] == 1) and
         Enum.all?([:subject_id | @fields], &(r[&1] == d[to_string(&1)])),
       do: r
  end

  defp reconcile(_, _), do: nil

  @doc "Current ownership across pages, including missing or erased projection evidence."
  @spec portfolio() :: {binary(), map()}
  def portfolio do
    heads =
      from e in Event,
        where: e.contract == "crm.bookings" and not is_nil(e.payload["booking_id"]),
        distinct: e.stream_id,
        order_by: [asc: e.stream_id, desc: e.stream_version],
        select: %{
          position: e.position,
          booking: fragment("?->>'booking_id'", e.payload),
          company: fragment("?->>'company_id'", e.payload),
          opportunity: fragment("?->>'opportunity_id'", e.payload),
          subject: fragment("?->>'subject_id'", e.payload)
        }

    rows =
      Repo.all(
        from(h in subquery(heads),
          left_join: r in @table,
          on: r.booking_id == h.booking and r.position == h.position,
          left_join: o in "opportunities",
          on: o.opportunity_id == h.opportunity,
          left_join: c in "companies",
          on: c.company_id == h.company,
          order_by: h.booking,
          select: %{
            booking: h.booking,
            company: h.company,
            revision_position: h.position,
            erased: is_nil(r.sealed),
            withdrawn: is_nil(h.subject),
            opportunity: h.opportunity,
            linked_company: o.company_id,
            opportunity_deleted: o.deleted,
            company_deleted: c.deleted
          }
        ),
        @opts
      )

    active = Enum.reject(rows, & &1.withdrawn)

    streams =
      for row <- active,
          {kind, id} <- [company: row.company, opportunity: row.opportunity],
          uniq: true,
          do: EhosContract.Key.stream(kind, [id])

    lifecycle =
      Repo.one(
        from(e in Event,
          where:
            e.stream_id in ^streams and
              e.type in ^~w(crm.companies.deleted crm.companies.restored crm.companies.destroyed crm.opportunities.deleted crm.opportunities.restored crm.opportunities.destroyed),
          select: max(e.position)
        ),
        @opts
      )

    digest = :crypto.hash(:sha256, :erlang.term_to_binary({active, lifecycle}))
    {digest, Enum.group_by(rows, & &1.company, & &1.booking)}
  end

  @spec ids(binary()) :: list()
  def ids(company) do
    Repo.all(
      from(e in Event,
        where: e.contract == "crm.bookings" and e.payload["company_id"] == ^company,
        distinct: true,
        select: e.payload["booking_id"]
      ),
      @opts
    )
  end

  @spec subjects(atom(), binary()) :: list()
  def subjects(key, id) do
    name = to_string(key)

    events =
      Repo.all(
        from(e in Event,
          where: e.contract == "crm.bookings" and fragment("? ->> ? = ?", e.payload, ^name, ^id),
          select: e.payload["subject_id"]
        ),
        @opts
      )

    indexed =
      Repo.all(from(r in @table, where: field(r, ^key) == ^id, select: r.subject_id), @opts)

    owners = MapSet.new(events)
    true = MapSet.subset?(MapSet.new(indexed), owners)
    owners |> MapSet.delete(nil) |> MapSet.to_list()
  end
end

defmodule Crm.Bookings.Erase do
  @moduledoc "Retry destruction from original event ownership even during projection rebuild."
  use Crm.Contracts.Bookings, effect: :erase_destroyed_booking_evidence
  @impl true
  def company_destroyed(e), do: erase(:company_id, e.company_id)
  @impl true
  def opportunity_destroyed(e), do: erase(:opportunity_id, e.opportunity_id)

  import Ecto.Query

  defp recorded?(table, id) do
    Crm.Repo.exists?(
      from(r in table, where: r.subject_type == "booking_evidence" and r.subject_id == ^id),
      log: false
    )
  end

  defp erase(key, id) do
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_booking_evidence)

    Enum.each(Crm.Bookings.Register.subjects(key, id), fn subject ->
      {:ok, _} = EhosContract.erase(:booking_evidence, subject, actor: actor)
      true = recorded?("ehos_contract_erasures", subject)
      false = recorded?("ehos_contract_subject_keys", subject)
    end)
  end
end

defmodule Crm.Bookings.Plans do
  @moduledoc "Immutable starting-year benchmarks."
  use Crm.Contracts.Bookings, read_model: :booking_day_benchmarks
  import Ecto.Query
  alias Crm.Repo
  @fields ~w(benchmark_id revision annual_days source_code from through)a
  @impl true
  def booking_day_benchmark_set(e) do
    Repo.insert_all("booking_day_benchmarks", [Map.take(e, @fields)])
    :ok
  end

  @impl true
  def reset do
    Repo.delete_all("booking_day_benchmarks")
    :ok
  end

  @spec get(binary(), integer() | nil) :: map() | nil | :unavailable
  def get(id, revision \\ nil) do
    stream = EhosContract.Key.stream(:booking_day_benchmark, [id])

    events =
      from e in EhosContract.Event,
        where: e.stream_id == ^stream and e.contract == "crm.bookings",
        order_by: [desc: e.stream_version],
        limit: 1,
        select: e.payload

    query = if revision, do: where(events, [e], e.stream_version == ^revision), else: events
    verify(id, Repo.one(query))
  end

  defp verify(_, nil), do: nil

  defp verify(id, %{"revision" => n} = data) do
    r =
      Repo.one(
        from r in "booking_day_benchmarks",
          where: r.benchmark_id == ^id and r.revision == ^n,
          select: map(r, ^@fields)
      )

    result = r && Map.put(r, :unit, :day)
    if result && Jason.decode!(Jason.encode!(result)) == data, do: result, else: :unavailable
  end
end
