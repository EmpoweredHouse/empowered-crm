defmodule Crm.CustomValues.Store do
  @moduledoc """
  Each projection owns a lifecycle row with an empty field ID, outside the UUID namespace.
  It advances on trash and restore independently of every field revision.
  """
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias Crm.{CustomFields, CustomValues}
  alias EhosContract.{Personal, SubscriptionRecord}
  @opts [log: false, telemetry_event: nil]
  @columns ~w(record_id field_id revision lifecycle_revision field_version status sealed)a

  @spec start(String.t(), String.t()) :: :ok
  def start(table, id) do
    repo().insert_all(
      table,
      [%{record_id: id, field_id: "", revision: 0, lifecycle_revision: 0, status: "active"}],
      @opts
    )

    :ok
  end

  @spec delete(String.t(), String.t(), atom()) :: :ok
  def delete(table, id, kind), do: lifecycle(table, id, kind, "active", "trash")

  @spec restore(String.t(), String.t(), atom()) :: :ok
  def restore(table, id, kind), do: lifecycle(table, id, kind, "trash", "active")

  defp lifecycle(table, id, kind, prior, status) do
    # Revision participates in the primary key, so a second marker can coexist with revision zero.
    duplicates =
      from r in table,
        where: r.record_id == ^id and r.field_id == "" and r.revision != 0,
        select: r.revision

    marker =
      from r in table,
        where:
          r.record_id == ^id and r.field_id == "" and r.revision == 0 and
            r.status == ^prior and r.lifecycle_revision >= 0 and is_nil(r.field_version) and
            is_nil(r.sealed) and not exists(subquery(duplicates))

    case repo().update_all(marker, [set: [status: status], inc: [lifecycle_revision: 1]], @opts) do
      {1, _} -> :ok
      {0, _} -> confirm_forgotten!(table, id, subject(kind))
    end
  end

  # Direct erasure forgets even a never-edited record. A missing key alone proves nothing.
  defp confirm_forgotten!(table, id, type) do
    erased = Personal.erased_among(repo(), [{type, id}])

    unless MapSet.member?(erased, {Atom.to_string(type), id}) and
             not repo().exists?(from(r in table, where: r.record_id == ^id), @opts) do
      raise "missing or invalid custom value lifecycle row"
    end

    :ok
  end

  @spec forget(String.t(), String.t()) :: :ok
  def forget(table, id) do
    repo().delete_all(from(r in table, where: r.record_id == ^id), @opts)
    :ok
  end

  @spec reset(String.t()) :: :ok
  def reset(table) do
    repo().delete_all(table, @opts)
    :ok
  end

  @spec set(String.t(), String.t(), atom(), struct()) :: :ok
  def set(_, _, _, %{value_json: %EhosContract.Erased{}}), do: :ok

  def set(table, id, type, %{subject_id: id} = e) do
    subject = {type, id}
    # The event append already established the key. Projection replay must never create one.
    keys = Personal.for_reading(repo(), [subject])
    {{name, ^id, version}, key} = Enum.max_by(keys, fn {{_, _, v}, _} -> v end)
    seal = Personal.sealer(%{{name, id} => {version, key}}, table)
    write(table, id, e, "set", seal.(path(e), subject, e.value_json))
  end

  @spec clear(String.t(), String.t(), atom(), struct()) :: :ok
  def clear(table, id, _, %{subject_id: id} = e), do: write(table, id, e, "cleared", nil)
  defp path(e), do: "#{e.field_id}.#{e.revision}.#{e.field_version}.#{e.lifecycle_revision}"

  defp write(table, id, e, status, sealed) do
    if String.ends_with?(table, "_values") do
      repo().delete_all(
        from(r in table, where: r.record_id == ^id and r.field_id == ^e.field_id),
        @opts
      )
    end

    row = Map.take(e, [:field_id, :field_version, :revision, :lifecycle_revision])

    repo().insert_all(
      table,
      [Map.merge(row, %{record_id: id, status: status, sealed: sealed})],
      @opts
    )

    :ok
  end

  defp subject(:company), do: :company_custom_values
  defp subject(:opportunity), do: :opportunity_custom_values
  defp subject(:person), do: :person
  defp table(k, :current), do: "#{k}_custom_values"
  defp table(k, :history), do: "#{k}_custom_value_changes"

  defp ready?(kind) do
    names =
      for mode <- [:current, :history],
          do:
            "crm.#{%{company: "companies", person: "people", opportunity: "opportunities"}[kind]}:read_model:#{table(kind, mode)}"

    CustomFields.ready?() and
      not repo().exists?(
        from s in SubscriptionRecord, where: s.name in ^names and s.status != "running"
      )
  end

  defp rows(table, ids, field),
    do:
      from(r in table,
        where: r.record_id in ^ids and r.field_id == ^field,
        select: map(r, @columns)
      )

  defp active(table, ids) do
    repo().all(from(r in rows(table, ids, ""), where: r.status == "active"), @opts)
    |> Map.new(&{&1.record_id, &1.lifecycle_revision})
  end

  defp open(table, kind, r),
    do: open(table, kind, r, Personal.for_reading(repo(), [{subject(kind), r.record_id}]))

  defp open(_, _, %{status: "cleared", sealed: nil}, _), do: {:ok, nil}

  defp open(table, kind, %{status: "set"} = r, keys) do
    sub = {subject(kind), r.record_id}
    Personal.opener(keys, table).(path(r), sub, r.sealed)
  rescue
    ArgumentError -> :error
  end

  defp open(_, _, _, _), do: :error

  @spec matches?(String.t(), String.t(), map()) :: boolean()
  def matches?(id, _name, params) do
    event = repo().one!(from(e in EhosContract.Event, where: e.command_id == ^id), @opts)
    CustomValues.matches?(EhosContract.Consumer.decode!(event), params)
  end

  @spec facts(struct(), atom(), atom(), map()) :: map()
  def facts(actor, kind, op, c) do
    :ok = EhosContract.Store.lock(repo())
    id = Map.fetch!(c, CustomValues.id(kind))
    field = CustomFields.definition(c.field_id)
    current = table(kind, :current)
    life = active(current, [id])[id]
    row = repo().one(rows(current, [id], c.field_id), @opts)

    available =
      CustomValues.allowed?(actor, kind, op) and ready?(kind) and field != nil and
        field["record_kind"] == to_string(kind) and field["status"] == "active" and
        is_integer(life) and life == active(table(kind, :history), [id])[id] and
        readable?(kind, id, c.field_id, row)

    facts = %{
      subject_id: id,
      field_available: available,
      field_version_current: available and field["version"] == c.expected_field_version,
      revision_current:
        life == c.expected_lifecycle_revision and
          if(row, do: row.revision, else: 0) == c.expected_revision
    }

    if op == :set,
      do: Map.put(facts, :value_valid, CustomValues.Value.valid?(field, c.value_json)),
      else: Map.put(facts, :value_present, match?(%{status: "set"}, row))
  end

  defp readable?(kind, id, field, row) do
    h = table(kind, :history)

    latest =
      repo().one(from(r in rows(h, [id], field), order_by: [desc: r.revision], limit: 1), @opts)

    consistent?(kind, row, latest)
  end

  defp consistent?(_, nil, nil), do: true

  defp consistent?(kind, %{} = r, %{} = h) do
    with true <- Map.delete(r, :sealed) == Map.delete(h, :sealed),
         {:ok, v} <- open(table(kind, :current), kind, r) do
      open(table(kind, :history), kind, h) == {:ok, v}
    else
      _ -> false
    end
  end

  defp consistent?(_, _, _), do: false

  @doc "Match the selected event revision to its sealed row and both live lifecycle markers."
  @spec evidence(atom(), binary(), binary(), map(), boolean()) :: map()
  def evidence(kind, id, field, record, current?) do
    true = ready?(kind)
    h = table(kind, :history)
    t = table(kind, :current)

    for source <- [t, h] do
      [%{revision: 0, status: "active", lifecycle_revision: n, sealed: nil, field_version: nil}] =
        repo().all(rows(source, [id], ""), @opts)

      true = n == record.current
    end

    events =
      Enum.filter(
        record.events,
        &(&1.payload["field_id"] == field and
            String.ends_with?(&1.type, [".custom_value_set", ".custom_value_cleared"]))
      )

    true = Enum.with_index(events, 1) |> Enum.all?(fn {e, n} -> e.payload["revision"] == n end)
    version = length(events)
    query = from r in rows(h, [id], field), where: r.revision <= ^version, order_by: r.revision
    history = repo().all(query, @opts)
    true = length(history) == version

    true =
      Enum.zip(history, events)
      |> Enum.all?(fn {r, e} ->
        e.payload["subject_id"] == id and
          Enum.all?(
            [:revision, :field_version, :lifecycle_revision],
            &(r[&1] == e.payload[to_string(&1)])
          ) and
          r.status == if(String.ends_with?(e.type, "_set"), do: "set", else: "cleared")
      end)

    selected = List.last(history)

    if current? do
      now = repo().one(rows(t, [id], field), @opts)
      true = consistent?(kind, now, selected) and readable?(kind, id, field, now)
    end

    selected_value(h, kind, selected, List.last(events))
  end

  defp selected_value(_, _, nil, nil),
    do: %{revision: 0, field_version: nil, lifecycle_revision: nil, value: :never, at: nil}

  defp selected_value(h, kind, r, e) do
    {:ok, raw} = open(h, kind, r)
    true = raw == Map.get(EhosContract.Consumer.decode!(e), :value_json)

    Map.take(r, [:revision, :field_version, :lifecycle_revision])
    |> Map.put(:value, raw || :cleared)
    |> Map.put(:at, e.occurred_at)
  end

  @spec read(atom(), atom(), struct(), struct(), module()) :: list()
  def read(kind, mode, p, actor, module) do
    input = Map.new(Map.from_struct(p), fn {k, v} -> {to_string(k), v} end)

    if CustomValues.allowed?(actor, kind, mode) and CustomValues.valid_input?(kind, mode, input) and
         CustomFields.Rules.id?(p.field_id) do
      Crm.ReadModels.consistent(fn ->
        field = CustomFields.definition(p.field_id)

        if ready?(kind) and field != nil and field["record_kind"] == to_string(kind) and
             (mode == :history or field["status"] == "active"),
           do: fetch(kind, mode, p, module, field),
           else: []
      end)
    else
      []
    end
  end

  defp fetch(kind, :current, p, module, field) do
    t = table(kind, :current)
    ids = String.split(p.record_ids, ",")
    lives = active(t, ids)
    data = repo().all(rows(t, ids, p.field_id), @opts) |> Map.new(&{&1.record_id, &1})

    keys =
      Personal.for_reading(
        repo(),
        for({id, %{status: "set"}} <- data, Map.has_key?(lives, id), do: {subject(kind), id})
      )

    for id <- ids, life = lives[id], reduce: [] do
      acc ->
        case current(kind, data[id], keys) do
          {:ok, status, rev, version, value} ->
            item =
              struct!(module, [
                {CustomValues.id(kind), id},
                field_id: p.field_id,
                field_version: field["version"],
                lifecycle_revision: life,
                status: status,
                revision: rev,
                value_field_version: version,
                value_json: value
              ])

            [item | acc]

          _ ->
            acc
        end
    end
    |> Enum.reverse()
  end

  defp fetch(kind, :history, p, module, _) do
    t = table(kind, :history)
    id = Map.fetch!(p, CustomValues.id(kind))
    cursor = CustomValues.cursor(p.cursor)
    base = rows(t, [id], p.field_id)
    q = if cursor == :start, do: base, else: where(base, [r], r.revision < ^cursor)

    if active(t, [id])[id] do
      keys = Personal.for_reading(repo(), [{subject(kind), id}])

      repo().all(from(r in q, order_by: [desc: r.revision], limit: ^p.limit), @opts)
      |> Enum.reduce_while([], fn r, acc ->
        case open(t, kind, r, keys) do
          {:ok, v} ->
            item =
              struct!(module, [
                {CustomValues.id(kind), id},
                field_id: r.field_id,
                field_version: r.field_version,
                lifecycle_revision: r.lifecycle_revision,
                status: String.to_existing_atom(r.status),
                revision: r.revision,
                value_json: v
              ])

            {:cont, [item | acc]}

          _ ->
            {:halt, []}
        end
      end)
      |> Enum.reverse()
    else
      []
    end
  end

  defp current(_, nil, _), do: {:ok, :never_entered, 0, nil, nil}

  defp current(kind, r, keys) do
    with {:ok, v} <- open(table(kind, :current), kind, r, keys),
         do: {:ok, String.to_existing_atom(r.status), r.revision, r.field_version, v}
  end
end
