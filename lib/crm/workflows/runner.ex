defmodule Crm.Workflows.Runner do
  @moduledoc """
  Runs a workflow's active version as `:workflow`, an Oban job on the queue `workflows` per run
  and step: it records that the run started, each step it completed and how it ended, and keeps
  what the run knows (the trigger, what each step found) in `workflow_run_contexts`. A step
  refused by a contract's rule fails the run with the rule's name. A delay, and a wait for an event,
  are the same job scheduled later, so a run survives a deploy.

  - **create, update, delete a record**: the step's command (`Crm.Workflows.Calls`), its new
    record's id kept as `{{steps.N.id}}`;
  - **find records**: the step's query, its rows and their count kept;
  - **if**: a test; when it fails, the next `skip` steps (one by default) are passed over;
  - **for each**: the next step, once per row the step before found, as `{{item.…}}`;
  - **delay**: `minutes` later;
  - **wait for an event**: until the timeline shows the event on the trigger's record, at most a
    week;
  - **send an email**: through EHOS's mail API, as campaigns do.
  """

  # A step that waits schedules itself again while its own job still runs, so each wake is a job
  # of its own: `wake` counts them, and is part of what makes a job unique.
  use Oban.Worker,
    queue: :workflows,
    max_attempts: 2,
    unique: [period: :infinity, keys: [:run_id, :step, :wake], states: :incomplete]

  import Ecto.Query

  require Logger

  alias Crm.Contracts.Workflows.Events, as: E
  alias Crm.ReadModels
  alias Crm.Workflows.{Calls, Tables, Template}
  alias EhosContract.Actor

  @wait_for_event_limit 7 * 24 * 3600

  @doc "Starts a run: `run_id`, `workflow_id`, `version_id`, `trigger`, `record_id`, `payload`."
  def start(run) do
    payload =
      case run[:payload] && Jason.decode(run.payload) do
        {:ok, decoded} -> decoded
        _none -> nil
      end

    context = %{
      "trigger" => %{
        "kind" => to_string(run.trigger),
        "record_id" => run[:record_id],
        "payload" => payload
      },
      "steps" => %{}
    }

    # The run's row says it started: what starts it again, a trigger read twice or an effect
    # delivered again, finds the row and starts nothing, even once the run has ended. The row and
    # the run's first job are written together, or neither is.
    {:ok, _} =
      Crm.Repo.transaction(fn ->
        case Crm.Repo.insert_all(
               "workflow_run_contexts",
               [%{run_id: run.run_id, context: context}],
               on_conflict: :nothing
             ) do
          {0, _} -> :ok
          {1, _} -> {:ok, _job} = enqueue(run)
        end
      end)

    :ok
  end

  defp enqueue(run) do
    Oban.insert(
      new(%{
        run_id: run.run_id,
        workflow_id: run.workflow_id,
        version_id: run.version_id,
        trigger: to_string(run.trigger),
        record_id: run[:record_id],
        step: 0,
        wake: 0
      })
    )
  end

  @doc "A run's id, derived from what started it, so it starts once."
  def run_id(kind, source) do
    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12, _::binary>> =
      Base.encode16(:crypto.hash(:sha256, "run:#{kind}:#{source}"), case: :lower)

    Enum.join([a, b, c, d, e], "-")
  end

  # A job tried again was cut off on its way: a node killed under it, or a fault outside its steps.
  # Its steps may have run, an email been sent, so the run is ended rather than run again.
  @impl Oban.Worker
  def perform(%Oban.Job{attempt: attempt, args: %{"run_id" => run, "step" => index} = args})
      when attempt > 1 do
    started(args)
    record(%E.Halted{run_id: run, index: index, reason: "interrupted"}, "end:" <> run)
    forget(run)
  end

  def perform(%Oban.Job{args: %{"run_id" => run, "step" => index} = args}) do
    started(args)

    version = ReadModels.get(Tables.versions(), args["version_id"])
    steps = Enum.map((version && version.steps) || [], &plain/1)
    go(args, steps, index, context(run))
  end

  defp started(%{"step" => 0, "run_id" => run} = args) do
    record(
      %E.Started{
        run_id: run,
        workflow_id: args["workflow_id"],
        version_id: args["version_id"],
        trigger: String.to_existing_atom(args["trigger"]),
        record_id: args["record_id"]
      },
      "start:" <> run
    )
  end

  defp started(_args), do: :ok

  defp go(args, steps, index, context) do
    run = args["run_id"]

    case Enum.at(steps, index) do
      nil ->
        record(%E.Completed{run_id: run}, "end:" <> run)
        forget(run)

      step ->
        case run_step(step, steps, index, context, args) do
          {:next, outcome, context, skip} ->
            done(run, index, step, outcome, context)
            go(args, steps, index + 1 + skip, context)

          {:later, seconds, context} ->
            save(run, context)
            wake = (args["wake"] || 0) + 1

            Oban.insert(
              new(Map.merge(args, %{"step" => index, "wake" => wake}), schedule_in: seconds)
            )

            :ok

          {:halted, reason} ->
            record(%E.Halted{run_id: run, index: index, reason: reason}, "end:" <> run)
            forget(run)
        end
    end
  end

  # A step that crashes fails the run, which is not tried again: its job's steps would run again,
  # and an email step send again. What crashed is logged by its kind alone. A transient fault, the
  # database gone a moment, fails the run too: a run is done at most once.
  defp run_step(step, steps, index, context, args) do
    step(step, steps, index, context, args)
  rescue
    exception ->
      Logger.error(
        "workflow run #{args["run_id"]} crashed on step #{index}: #{inspect(exception.__struct__)}"
      )

      {:halted, "crashed"}
  end

  defp step(%{kind: kind} = step, _steps, index, context, args)
       when kind in [:create_record, :update_record, :delete_record] do
    with {:ok, input} <- Template.input(step.input, context),
         {:ok, identity} <- Calls.command(step.capability, input, "wf:#{args["run_id"]}:#{index}") do
      {:next, "ran",
       put_step(
         context,
         index,
         Map.put(identity, "id", identity |> Map.values() |> List.first())
       ), 0}
    else
      {:error, reason} -> {:halted, reason}
    end
  end

  defp step(%{kind: :find_records} = step, _steps, index, context, _args) do
    with {:ok, params} <- Template.input(step.input, context),
         {:ok, rows} <- Calls.query(step.capability, params) do
      {:next, "found #{length(rows)}",
       put_step(context, index, %{"count" => length(rows), "rows" => rows}), 0}
    else
      {:error, reason} -> {:halted, reason}
    end
  end

  # A test that does not hold skips the steps after it, never one before: a run only goes on.
  defp step(%{kind: :if_else} = step, _steps, _index, context, _args) do
    if Template.holds?(step.condition, context),
      do: {:next, "held", context, 0},
      else: {:next, "did not hold", context, max(step.skip || 1, 0)}
  end

  # The next step, once per row the step before found; then it is passed over.
  defp step(%{kind: :iterator}, steps, index, context, args) do
    rows = get_in(context, ["steps", Integer.to_string(index - 1), "rows"]) || []
    body = Enum.at(steps, index + 1)

    Enum.reduce_while(Enum.with_index(rows), {:next, "for #{length(rows)}", context, 1}, fn {row,
                                                                                             n},
                                                                                            acc ->
      item_args = %{args | "run_id" => "#{args["run_id"]}:#{n}"}

      case body && step(body, steps, index + 1, Map.put(context, "item", row), item_args) do
        {:next, _outcome, _context, _skip} -> {:cont, acc}
        {:halted, reason} -> {:halt, {:halted, reason}}
        _other -> {:cont, acc}
      end
    end)
  end

  defp step(%{kind: :delay} = step, _steps, index, context, _args) do
    key = "waited:#{index}"

    if context[key],
      do: {:next, "waited #{step.minutes} minutes", Map.delete(context, key), 0},
      else: {:later, (step.minutes || 1) * 60, Map.put(context, key, true)}
  end

  defp step(%{kind: :wait_for_event} = step, _steps, index, context, _args) do
    key = "waiting:#{index}"
    since = context[key] || DateTime.to_iso8601(DateTime.utc_now())
    {:ok, since_at, _} = DateTime.from_iso8601(since)

    cond do
      event_since?(get_in(context, ["trigger", "record_id"]), step.event, since_at) ->
        {:next, "#{step.event} happened", Map.delete(context, key), 0}

      DateTime.diff(DateTime.utc_now(), since_at) > @wait_for_event_limit ->
        {:halted, "waited_too_long"}

      true ->
        {:later, 60, Map.put(context, key, since)}
    end
  end

  defp step(%{kind: :send_email} = step, _steps, _index, context, _args) do
    mailer = Application.fetch_env!(:crm, Crm.Campaigns.Sender) |> Keyword.fetch!(:mailer)

    case mailer.deliver(
           to: [{:address, Template.text(step.to, context)}],
           subject: Template.text(step.subject, context),
           text: Template.text(step.text, context)
         ) do
      {:ok, [%{sent?: true}]} ->
        {:next, "sent", context, 0}

      {:ok, _refused} ->
        {:halted, "email_refused"}

      {:error, reason} ->
        {:halted, if(is_atom(reason), do: Atom.to_string(reason), else: "email_failed")}
    end
  end

  defp event_since?(nil, _event, _since), do: false

  defp event_since?(record_id, event, since) do
    from(a in "timeline_activities",
      where:
        a.record_id == ^record_id and a.happened_at >= ^since and
          fragment("?->>'name' = ?", a.data, ^event)
    )
    |> ReadModels.repo().exists?()
  end

  defp done(run, index, step, outcome, context) do
    save(run, context)

    record(
      %E.StepCompleted{run_id: run, index: index, kind: step.kind, outcome: outcome},
      "step:#{run}:#{index}"
    )
  end

  defp put_step(context, index, output),
    do: put_in(context, ["steps", Integer.to_string(index)], output)

  defp context(run),
    do:
      Crm.Repo.one(from(c in "workflow_run_contexts", where: c.run_id == ^run, select: c.context)) ||
        %{"steps" => %{}}

  # What a run found (rows of people, a webhook's body) is kept while it runs, outside the log
  # and its vault, and emptied once it ends; the row stays, and says the run started.
  defp forget(run) do
    Crm.Repo.update_all(from(c in "workflow_run_contexts", where: c.run_id == ^run),
      set: [context: %{}]
    )

    :ok
  end

  defp save(run, context),
    do:
      Crm.Repo.insert_all("workflow_run_contexts", [%{run_id: run, context: context}],
        on_conflict: {:replace, [:context]},
        conflict_target: :run_id
      )

  defp plain(%{__struct__: _} = step), do: Map.from_struct(step)
  defp plain(step), do: step

  defp record(event, key) do
    {:ok, _} =
      EhosContract.record(Crm.Contracts.Workflows, event,
        actor: Actor.system(:workflow),
        idempotency_key: key
      )
  end
end
