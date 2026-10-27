defmodule Crm.Campaigns.SuppressionsTable do
  @moduledoc "The read model `suppressions`: the people who unsubscribed and did not come back."

  use Crm.Contracts.Campaigns, read_model: :suppressions

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def unsubscribed(%Unsubscribed{} = e),
    do:
      ReadModels.put(Tables.suppressions(), %{
        person_id: e.person_id,
        unsubscribed_at: ReadModels.at(e)
      })

  @impl true
  def resubscribed(%Resubscribed{} = e), do: ReadModels.delete(Tables.suppressions(), e.person_id)

  @impl true
  def reset, do: ReadModels.reset(Tables.suppressions())
end
