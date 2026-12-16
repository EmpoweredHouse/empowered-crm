defmodule Crm.Explanations.History do
  @moduledoc "Checked stream prefixes inside the caller's repeatable read."
  import Ecto.Query
  alias Crm.Repo
  alias EhosContract.Event
  @opts [log: false, telemetry_event: nil]

  @spec position() :: integer()
  def position, do: Repo.aggregate(Event, :max, :position, @opts) || 0
  @spec anchor(integer()) :: binary()
  def anchor(p), do: Repo.one!(from(e in Event, where: e.position == ^p, select: e.id), @opts)

  @spec ready?(atom()) :: boolean()
  def ready?(kind) do
    plural = if kind == :company, do: "companies", else: "opportunities"
    name = "crm.#{plural}:read_model:#{plural}"

    not Repo.exists?(
      from(s in EhosContract.SubscriptionRecord,
        where: s.name == ^name and s.status != "running"
      ),
      @opts
    )
  end

  @spec stream(atom(), binary()) :: list()
  def stream(kind, id) do
    key = EhosContract.Key.stream(kind, [id])
    rows = Repo.all(from(e in Event, where: e.stream_id == ^key, order_by: e.position), @opts)
    verify(rows)
  end

  @spec verify(list()) :: list()
  def verify(rows) do
    unless Enum.with_index(rows, 1) |> Enum.all?(fn {e, n} -> e.stream_version == n end),
      do: throw(:unavailable)

    rows
  end

  @spec prefix(list(), integer()) :: list()
  def prefix(events, p), do: Enum.take_while(events, &(&1.position <= p))

  @spec record(atom(), binary(), integer()) :: map()
  def record(kind, id, p) do
    events = stream(kind, id)
    original = prefix(events, p)
    life = lifecycle(original)
    current = lifecycle(events)
    %{events: original, life: life, current: current, version: length(original)}
  end

  defp lifecycle([first | _] = events) do
    true = String.ends_with?(first.type, [".added", ".created"])

    Enum.reduce(events, 0, fn e, n ->
      cond do
        String.ends_with?(e.type, ".destroyed") -> throw(:unavailable)
        String.ends_with?(e.type, ".deleted") and rem(n, 2) == 0 -> n + 1
        String.ends_with?(e.type, ".restored") and rem(n, 2) == 1 -> n + 1
        String.ends_with?(e.type, [".deleted", ".restored"]) -> throw(:unavailable)
        true -> n
      end
    end)
    |> active()
  end

  defp lifecycle([]), do: throw(:unavailable)
  defp active(n) when rem(n, 2) == 0, do: n
  defp active(_), do: throw(:unavailable)

  @spec metric(binary(), integer(), DateTime.t(), map()) :: map()
  def metric(id, p, at, params) do
    %{history: history} = Crm.Metrics.Timeline.get(id)
    events = stream(:metric, id) |> prefix(p)
    rows = Enum.take(history, length(events))
    last = List.last(rows)
    version = last["active_version"]
    true = last["enabled"] and is_integer(version) and last["revision"] == length(events)

    active =
      Enum.find(
        Enum.reverse(rows),
        &(&1["version"] == version and &1["active_version"] == version)
      )

    d = active["definition"]
    date = Date.from_iso8601!(last["effective_date"])

    true =
      d["read_scope"] == "explicit_grants" and params.surface in d["surfaces"] and
        (is_nil(params.view_id) or "table" in d["surfaces"]) and
        not Date.after?(date, DateTime.to_date(at))

    %{
      definition: d,
      history: rows,
      fields: %{
        metric_id: id,
        metric_version: version,
        metric_revision: last["revision"],
        effective_date: date,
        as_of: at
      }
    }
  end
end
