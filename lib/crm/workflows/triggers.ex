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

  # How far before where it read up to each run reads the timeline again, for rows written late.
  @window 15 * 60

  # How long before that an event may have happened and still start a run: a row written late is
  # minutes late; one of an event days old is the timeline written again.
  @replay_guard 24 * 3600

  # How many minutes back a late run fires the schedules it missed.
  @catch_up 60 * 60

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

  # The timeline is written after its events commit, and its rows can arrive late: the trigger
  # reads by when a row was written, from where the last run read up to, less some minutes again
  # for the rows that committed late; so a run after the trigger was down reads all it missed.
  # A run's id comes from the version and the activity, so a row read twice starts one run
  # (`Crm.Workflows.Runner.start/1`). Rows of events long before that, a timeline written again,
  # start nothing; nor do those written before the trigger began watching.
  defp events(versions) do
    since = position("events", now())
    read_to = position("events_read", since)
    now = now()
    from = Enum.max([since, DateTime.add(read_to, -@window)], DateTime)
    happened_after = DateTime.add(read_to, -@replay_guard)
    names = versions |> Enum.map(& &1.trigger.event) |> Enum.uniq()

    activities =
      from(a in "timeline_activities",
        where:
          a.written_at > ^from and a.written_at <= ^now and a.happened_at >= ^happened_after and
            fragment("?->>'name'", a.data) in ^names,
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

    put_position("events_read", now)
  end

  # The database's clock, which stamps the timeline's rows.
  defp now do
    %{rows: [[at]]} = ReadModels.repo().query!("SELECT clock_timestamp()")
    DateTime.from_naive!(at, "Etc/UTC")
  end

  # A position kept, or `default` kept from now on.
  defp position(name, default) do
    ReadModels.repo().insert_all("workflow_cursors", [%{name: name, position: default}],
      on_conflict: :nothing,
      conflict_target: :name
    )

    ReadModels.repo().one(
      from(c in "workflow_cursors",
        where: c.name == ^name,
        select: type(c.position, :utc_datetime_usec)
      )
    )
  end

  defp put_position(name, at) do
    ReadModels.repo().insert_all("workflow_cursors", [%{name: name, position: at}],
      on_conflict: {:replace, [:position]},
      conflict_target: :name
    )

    :ok
  end

  # The minutes since the last one this job looked at, at most an hour back: a job that runs late,
  # behind a busy queue or a restart, still fires a schedule due meanwhile, once, at its latest
  # minute due, as a cron daemon does once it is back; not once for each minute missed. A run's
  # id names its minute, so a minute looked at twice fires once.
  defp schedules(versions) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> Map.put(:second, 0)
    earliest = DateTime.add(now, -@catch_up)

    first =
      case last_minute() do
        nil -> now
        last -> Enum.max([DateTime.add(last, 60), earliest], DateTime)
      end

    minutes = minutes(first, now)

    for version <- versions,
        {:ok, expression} <- [Oban.Cron.Expression.parse(version.trigger.cron || "")],
        minute = minutes |> Enum.filter(&Oban.Cron.Expression.now?(expression, &1)) |> List.last(),
        minute != nil do
      Runner.start(%{
        run_id: Runner.run_id("cron", "#{version.version_id}:#{DateTime.to_iso8601(minute)}"),
        workflow_id: version.workflow_id,
        version_id: version.version_id,
        trigger: :cron
      })
    end

    ReadModels.repo().insert_all("workflow_cursors", [%{name: "cron", position: now}],
      on_conflict: {:replace, [:position]},
      conflict_target: :name
    )

    :ok
  end

  defp minutes(first, last) do
    first
    |> Stream.iterate(&DateTime.add(&1, 60))
    |> Enum.take_while(&(DateTime.compare(&1, last) != :gt))
  end

  defp last_minute do
    ReadModels.repo().one(
      from(c in "workflow_cursors",
        where: c.name == "cron",
        select: type(c.position, :utc_datetime_usec)
      )
    )
  end
end
