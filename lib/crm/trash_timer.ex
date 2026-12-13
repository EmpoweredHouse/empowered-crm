defmodule Crm.TrashTimer do
  @moduledoc """
  Keeps an early purge pending until its exact deadline. EHOS 0.22 compares
  whole seconds and would consume the firing even if the decision refused it.
  """

  use Oban.Worker, queue: :events

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"at" => iso}} = job) do
    {:ok, deadline, _} = DateTime.from_iso8601(iso)

    case DateTime.diff(deadline, EhosContract.Clock.now(), :microsecond) do
      us when us > 0 -> {:snooze, div(us + 999_999, 1_000_000)}
      _ -> EhosContract.TimerJob.perform(job)
    end
  end
end
