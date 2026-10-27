defmodule Crm.Workflows.Triggers do
  @moduledoc """
  The triggers that fire by themselves, once a minute (Oban's cron): a record's event, read from
  the timeline as it is written, and a schedule, a crontab line in UTC. Each starts a run of the
  active version whose trigger it is, keyed by what fired it, so what is read twice starts
  nothing twice. The timeline is written after its events commit, so an event starts its run
  within a minute or two of it.
  """

  use Oban.Worker, queue: :workflows, max_attempts: 1, unique: [period: 50]

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Workflows.{Runner, Tables}

  # How far back each run reads the timeline again, for rows written late.
  @window 15 * 60

  @impl Oban.Worker
  def perform(_job) do
    versions = active_versions()
    events(Enum.filter(versions, &(&1.trigger.kind == :record_event)))
    schedules(Enum.filter(versions, &(&1.trigger.kind == :cron)))
    :ok
  end

  defp active_versions do
    from(v in "workflow_versions", where: v.status == "active", select: v.version_id)
    |> ReadModels.repo().all()
    |> Enum.map(&ReadModels.get(Tables.versions(), &1))
    |> Enum.map(
      &Map.update!(&1, :trigger, fn t -> if is_struct(t), do: Map.from_struct(t), else: t end)
    )
  end

  defp events([]), do: :ok

  # The timeline is written after its events commit, and its rows can arrive late: the trigger
  # reads by when a row was written, over the last minutes again each time, from when it started
  # watching. A run's id comes from the version and the activity, so a row read twice starts one
  # run (`Crm.Workflows.Runner.start/1`).
  defp events(versions) do
    from = Enum.max([watching_since(), DateTime.add(DateTime.utc_now(), -@window)], DateTime)
    names = versions |> Enum.map(& &1.trigger.event) |> Enum.uniq()

    activities =
      from(a in "timeline_activities",
        where: a.written_at > ^from and fragment("?->>'name'", a.data) in ^names,
        select: {a.activity_id, a.record_id, fragment("?->>'name'", a.data)}
      )
      |> ReadModels.repo().all()

    for {activity, record, name} <- activities,
        version <- versions,
        version.trigger.event == name do
      Runner.start(%{
        run_id: Runner.run_id("event", "#{version.version_id}:#{activity}"),
        workflow_id: version.workflow_id,
        version_id: version.version_id,
        trigger: :record_event,
        record_id: record
      })
    end

    :ok
  end

  # When the trigger first ran: what was written before is not its to start.
  defp watching_since do
    ReadModels.repo().insert_all(
      "workflow_cursors",
      [%{name: "events", position: DateTime.utc_now()}],
      on_conflict: :nothing,
      conflict_target: :name
    )

    ReadModels.repo().one(
      from(c in "workflow_cursors",
        where: c.name == "events",
        select: type(c.position, :utc_datetime_usec)
      )
    )
  end

  defp schedules(versions) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> Map.put(:second, 0)

    for version <- versions,
        {:ok, expression} <- [Oban.Cron.Expression.parse(version.trigger.cron || "")],
        Oban.Cron.Expression.now?(expression, now) do
      Runner.start(%{
        run_id: Runner.run_id("cron", "#{version.version_id}:#{DateTime.to_iso8601(now)}"),
        workflow_id: version.workflow_id,
        version_id: version.version_id,
        trigger: :cron
      })
    end
  end
end
