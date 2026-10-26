defmodule Crm.Timeline.Timeline do
  @moduledoc "A record's timeline, newest first."

  use Crm.Contracts.Timeline, query: :timeline

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Timeline.Activities

  @impl true
  def timeline(%Timeline{record_id: id}, _ctx) do
    ReadModels.rows(
      Activities.table(),
      from(r in "timeline_activities",
        where: r.record_id == ^id,
        order_by: [desc: r.happened_at, desc: r.activity_id]
      ),
      Row
    )
  end
end
