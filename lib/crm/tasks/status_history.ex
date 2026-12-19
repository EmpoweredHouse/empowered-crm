defmodule Crm.Tasks.StatusHistory do
  @moduledoc "Verified status evidence for already authorized task rows and command receipts."

  import Ecto.Query
  alias Crm.Contracts.Tasks.Events.{Created, StatusChanged}
  alias Crm.ReadModels
  alias Crm.Tasks.{PageAccess, Task}
  alias EhosContract.{Consumer, Event, Key}

  @spec decorate([map()], EhosContract.Actor.t()) :: [map()]
  def decorate(rows, actor) do
    histories =
      if rows != [] and Crm.Authorizer.direct?(actor, "crm.change_task_status") do
        rows |> Enum.map(& &1.task_id) |> readable(actor) |> histories()
      else
        %{}
      end

    Enum.map(rows, fn row ->
      events = Map.get(histories, Key.stream(:task, [row.task_id]), [])
      Map.put(row, :move, verify(row, events))
    end)
  end

  defp readable(ids, actor) do
    access = PageAccess.decision(actor)

    query =
      from t in "tasks",
        where: t.task_id in ^ids and not t.deleted,
        select: ^%{id: dynamic([t], t.task_id), access: access}

    ReadModels.repo().all(from t in subquery(query), where: t.access == "readable", select: t.id)
  end

  defp histories([]), do: %{}

  defp histories(ids) do
    streams = Enum.map(ids, &Key.stream(:task, [&1]))

    ReadModels.repo().all(
      from e in Event,
        where: e.stream_id in ^streams,
        order_by: [e.stream_id, e.stream_version]
    )
    |> Enum.group_by(& &1.stream_id)
  end

  @spec verify(map(), [Event.t()]) :: map() | nil
  def verify(%{task_id: id, status: status}, rows) do
    stream = Key.stream(:task, [id])
    initial = %{progress: nil, last_open_status: nil, status_event_id: nil}

    with [_ | _] <- rows,
         true <- Enum.all?(rows, &(&1.stream_id == stream and &1.contract == "crm.tasks")),
         true <- Enum.uniq_by(rows, & &1.id) == rows,
         %{progress: ^status} = state <-
           Enum.reduce_while(rows, {initial, 1, 0}, &fold(&1, &2, id)) |> finish() do
      state
    else
      _ -> nil
    end
  rescue
    # An undecodable event is never evidence that a task started in Done.
    _ in [ArgumentError, KeyError, MatchError, FunctionClauseError] -> nil
  end

  defp finish({state, _, _}), do: state
  defp finish(_), do: nil

  defp fold(%{stream_version: version, position: position} = row, {state, version, previous}, id)
       when is_integer(position) and position > previous do
    with {:ok, _} <- Ecto.UUID.cast(row.id),
         %{task_id: ^id} = event <- Consumer.decode!(row),
         true <- match?(%Created{}, event) == (version == 1),
         next when is_map(next) <- apply_event(state, event) do
      {:cont, {next, version + 1, position}}
    else
      _ -> {:halt, nil}
    end
  end

  defp fold(_, _, _), do: {:halt, nil}

  defp apply_event(state, %kind{} = event) when kind in [Created, StatusChanged] do
    if event.status in [:todo, :in_progress, :done], do: Task.evolve(state, event)
  end

  defp apply_event(state, _event), do: state

  # A confirmed move can remove its own card from a filtered page.
  @spec accepted?(EhosContract.Actor.t(), String.t()) :: boolean()
  def accepted?(actor, key) do
    ReadModels.repo().exists?(
      from c in EhosContract.CommandRecord,
        where:
          c.issued_by == ^EhosContract.Actor.label(actor) and c.idempotency_key == ^key and
            c.outcome == "accepted" and c.contract == "crm.tasks"
    )
  end

  @spec matches?(EhosContract.Receipt.t(), map()) :: boolean()
  def matches?(
        %{identity: %{task_id: id}, events: [%StatusChanged{task_id: id, status: status} = event]} =
          receipt,
        %{"task_id" => id, "status" => destination} = input
      ) do
    to_string(status) == destination and
      (not receipt.duplicate or original_marker?(id, event, input["expected_status_event_id"]))
  end

  def matches?(_, _), do: false

  defp original_marker?(_, _, nil), do: true

  defp original_marker?(id, event, expected) do
    stream = Key.stream(:task, [id])

    previous =
      ReadModels.repo().one(
        from e in Event,
          where:
            e.stream_id == ^stream and e.position < ^event.__meta__.position and
              e.type in ["crm.tasks.created", "crm.tasks.status_changed"],
          order_by: [desc: e.position],
          limit: 1,
          select: e.id
      )

    previous == expected
  end
end
