defmodule Crm.Campaigns.SuppressedPeople do
  @moduledoc "The people who unsubscribed and did not come back."

  use Crm.Contracts.Campaigns, query: :suppressed_people

  import Ecto.Query

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def suppressed_people(_query, _ctx),
    do:
      ReadModels.rows(
        Tables.suppressions(),
        from(r in "campaign_suppressions", order_by: r.person_id),
        Row
      )
end
