defmodule Crm.Import.Scheduler do
  @moduledoc """
  Runs every account's imports every five minutes (Oban's cron, `config/config.exs`): a run of
  mail and one of calendar for each account that has tokens.
  """

  use Oban.Worker, queue: :import, max_attempts: 1

  import Ecto.Query

  @impl Oban.Worker
  def perform(_job) do
    from(t in "provider_tokens", select: t.connected_account_id)
    |> Crm.Repo.all()
    |> Enum.each(fn id ->
      Crm.Import.Job.enqueue(id, "mail")
      Crm.Import.Job.enqueue(id, "calendar")
    end)
  end
end
