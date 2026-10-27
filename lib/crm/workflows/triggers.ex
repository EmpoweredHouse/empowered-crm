defmodule Crm.Workflows.Triggers do
  @moduledoc """
  The triggers that fire by themselves, once a minute (Oban's cron): a record's event, read from
  the timeline after the position this job kept, and a schedule, a crontab line in UTC. Each
  starts a run of the active version whose trigger it is, keyed by what fired it, so a minute
  read twice starts nothing twice. The timeline is written after its events commit, so an event
  starts its run within a minute or two of it.
  """

  use Oban.Worker, queue: :workflows, max_attempts: 1, unique: [period: 50]

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Workflows.{Runner, Tables}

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

  defp events(versions) do
    since = cursor()
    now = DateTime.utc_now()

    activities =
      from(a in "timeline_activities",
        where: a.happened_at > ^since and a.happened_at <= ^now,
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

    ReadModels.repo().insert_all("workflow_cursors", [%{name: "events", position: now}],
      on_conflict: {:replace, [:position]},
      conflict_target: :name
    )
  end

  # Where the event trigger read up to; from now on, the first time.
  defp cursor do
    case ReadModels.repo().one(
           from(c in "workflow_cursors", where: c.name == "events", select: c.position)
         ) do
      nil -> DateTime.utc_now()
      at -> at
    end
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
