defmodule Crm.Metrics.Timeline do
  @moduledoc "Reconcile both in-transaction histories against the ordered stream before selecting policy."
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias Crm.Metrics
  @opts [log: false, telemetry_event: nil]
  @policy ~w(revision active_version effective_date enabled)
  @fields ~w(metric_id definition version revision active_version effective_date enabled)
  @dependency ~w(metric_id version revision field_ids review_digest)

  def get(id) do
    if Crm.CustomFields.Rules.id?(id) and Metrics.ready?(), do: Map.get(load(id), id)
  end

  def catalogue(kind) do
    Stream.unfold("", fn cursor ->
      ids =
        repo().all(
          from(m in "metrics",
            where: m.record_kind == ^to_string(kind) and m.metric_id > ^cursor,
            order_by: m.metric_id,
            limit: 32,
            select: m.metric_id
          ),
          @opts
        )

      if ids != [] do
        timelines = load(ids)
        {Enum.map(ids, &timelines[&1]), List.last(ids)}
      end
    end)
    |> Stream.concat()
  end

  def load(id \\ nil) do
    ids = if id, do: List.wrap(id)
    streams = if ids, do: Enum.map(ids, &EhosContract.Key.stream(:metric, [&1]))

    events =
      from e in EhosContract.Event,
        where: e.contract == "crm.organization_metrics",
        select: {type(^"event", :string), e.position, e.stream_version, e.payload, e.stream_id}

    query = if streams, do: from(e in events, where: e.stream_id in ^streams), else: events

    # UNION ALL preserves duplicate evidence and gives every arm the same MVCC snapshot.
    ~w(metric_history metric_formula_history metric_formula_dependencies)
    |> Enum.reduce(query, fn table, acc ->
      rows =
        from r in table,
          select: {type(^table, :string), r.revision, r.revision, r.data, r.metric_id}

      scoped = if ids, do: from(r in rows, where: r.metric_id in ^ids), else: rows
      union_all(acc, ^scoped)
    end)
    |> repo().all(@opts)
    |> Enum.group_by(&identity/1)
    |> Map.new(fn {k, rows} -> {k, reconcile(k, rows)} end)
  end

  defp identity({"event", _, _, _, "metric:" <> id}), do: id
  defp identity({"event", _, _, _, _}), do: nil
  defp identity({_, _, _, _, id}), do: id

  defp reconcile(nil, _), do: nil

  defp reconcile(id, rows) do
    ordered = Enum.sort_by(rows, &elem(&1, 1))
    events = for {"event", _, n, d, _} <- ordered, do: {n, d}
    deps = for {"metric_formula_dependencies", _, n, d, _} <- ordered, do: {n, d}

    history =
      for {tag, _, n, d, _} <- ordered,
          tag in ~w(metric_history metric_formula_history),
          do: {n, d}

    if Enum.all?(events, fn {_, d} -> d["metric_id"] == id end), do: verify(history, events, deps)
  end

  defp verify([_ | _] = rows, events, deps) when length(rows) == length(events) do
    activations = for {r, %{"field_ids" => _} = d} <- rows, do: {r, Map.take(d, @dependency)}

    if deps == activations and
         Enum.zip(rows, events) |> Enum.with_index(1) |> Enum.all?(&matches?/1) do
      history = Enum.map(rows, &elem(&1, 1))
      last = List.last(history)
      versions = Map.new(history, &{&1["version"], &1})
      latest = Enum.max(Map.keys(versions))

      %{
        latest: policy(versions[latest], last),
        active: policy(versions[last["active_version"]], last),
        versions: versions,
        history: history,
        fields: if(activations == [], do: [], else: elem(List.last(activations), 1)["field_ids"])
      }
    end
  end

  defp verify(_, _, _), do: nil

  defp matches?({{{n, d}, {n, event}}, n}),
    do: d["revision"] == n and compact(d) == compact(event)

  defp matches?(_), do: false
  defp compact(m), do: Map.reject(m, fn {_, v} -> is_nil(v) end)
  defp policy(nil, _), do: nil
  defp policy(d, last), do: Map.merge(Map.take(d, @fields), Map.take(last, @policy))

  def package(%{history: history}, version),
    do: Enum.find(history, &(&1["version"] == version and is_binary(&1["formula_json"])))

  def package(_, _), do: nil

  def version(t, v) do
    cond do
      t.latest["version"] == v -> Map.merge(t.latest, Map.take(t.versions[v], ["source_version"]))
      t.latest["active_version"] == v -> t.active
      t.versions[v] -> Map.take(t.versions[v], @fields ++ ["source_version"])
      true -> nil
    end
  end

  def clear?(id),
    do: Metrics.ready?() and Enum.all?(load(), fn {_, t} -> t != nil and id not in t.fields end)
end
