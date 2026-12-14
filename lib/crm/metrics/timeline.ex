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

  def load(id \\ nil) do
    old = rows("metric_history", id)
    new = rows("metric_formula_history", id)
    deps = rows("metric_formula_dependencies", id)

    events =
      from e in EhosContract.Event,
        where: e.contract == "crm.organization_metrics",
        order_by: e.position,
        select: {e.stream_version, e.payload}

    query =
      if id,
        do: from(e in events, where: fragment("?->>'metric_id'", e.payload) == ^id),
        else: events

    streams = repo().all(query, @opts) |> Enum.group_by(fn {_, d} -> d["metric_id"] end)

    for k <- Enum.uniq(Map.keys(streams) ++ Map.keys(old) ++ Map.keys(new) ++ Map.keys(deps)),
        into: %{} do
      history = Enum.sort_by(Map.get(old, k, []) ++ Map.get(new, k, []), &elem(&1, 0))
      {k, verify(history, streams[k], Map.get(deps, k, []))}
    end
  end

  defp rows(table, id) do
    q = from r in table, order_by: r.revision, select: {r.metric_id, r.revision, r.data}
    query = if id, do: from(r in q, where: r.metric_id == ^id), else: q
    repo().all(query, @opts) |> Enum.group_by(&elem(&1, 0), fn {_, r, d} -> {r, d} end)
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
