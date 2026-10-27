defmodule Crm.Workflows.RunsTable do
  @moduledoc "The read model `runs`: each run, the steps it completed, and how it ended."

  use Crm.Contracts.Workflows, read_model: :runs

  alias Crm.ReadModels
  alias Crm.Workflows.Tables

  @impl true
  def started(%Started{} = e),
    do:
      ReadModels.put(Tables.runs(), %{
        run_id: e.run_id,
        workflow_id: e.workflow_id,
        version_id: e.version_id,
        trigger: e.trigger,
        record_id: e.record_id,
        status: :running,
        steps: [],
        failure: nil,
        started_at: ReadModels.at(e),
        ended_at: nil
      })

  @impl true
  def step_completed(%StepCompleted{} = e),
    do: change(e, &%{&1 | steps: &1.steps ++ ["#{e.index} #{e.kind}: #{e.outcome}"]})

  @impl true
  def completed(%Completed{} = e),
    do: change(e, &%{&1 | status: :completed, ended_at: ReadModels.at(e)})

  @impl true
  def halted(%Halted{} = e),
    do:
      change(
        e,
        &%{
          &1
          | status: :failed,
            failure: "step #{e.index}: #{e.reason}",
            ended_at: ReadModels.at(e)
        }
      )

  @impl true
  def reset, do: ReadModels.reset(Tables.runs())

  defp change(e, fun), do: ReadModels.update(Tables.runs(), e.run_id, fun)
end
