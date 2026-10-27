defmodule Crm.Campaigns.FindList do
  @moduledoc "One list."

  use Crm.Contracts.Campaigns, query: :find_list

  import Ecto.Query

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def find_list(%FindList{list_id: id}, _ctx),
    do: ReadModels.row(Tables.lists(), from(r in "campaign_lists", where: r.list_id == ^id), Row)
end
