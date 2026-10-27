defmodule Crm.Campaigns.Suppression do
  @moduledoc "What a suppression decides: a person who unsubscribed is brought back by a member."

  use Crm.Contracts.Campaigns, aggregate: :suppression

  @impl true
  def resubscribe_person(%ResubscribePerson{person_id: id}, _state),
    do: emit(%Resubscribed{person_id: id})
end
