defmodule Crm.Campaigns.Tables do
  @moduledoc "Where the read models of `crm.campaigns` keep their rows."

  alias Crm.ReadModels

  @doc false
  def lists,
    do: %ReadModels{
      contract: Crm.Contracts.Campaigns,
      read_model: :lists,
      table: "campaign_lists",
      key: :list_id,
      columns: &%{name: &1.name}
    }

  @doc false
  def campaigns,
    do: %ReadModels{
      contract: Crm.Contracts.Campaigns,
      read_model: :campaigns,
      table: "campaigns",
      key: :campaign_id,
      columns: &%{status: Atom.to_string(&1.status), send_at: &1.send_at, added_at: &1.added_at}
    }

  @doc false
  def deliveries,
    do: %ReadModels{
      contract: Crm.Contracts.Campaigns,
      read_model: :deliveries,
      table: "campaign_deliveries",
      key: :delivery_id,
      columns:
        &%{
          campaign_id: &1.campaign_id,
          person_id: &1.person_id,
          state: Atom.to_string(&1.state),
          queued_at: &1.queued_at,
          sent_at: &1.sent_at
        }
    }

  @doc false
  def suppressions,
    do: %ReadModels{
      contract: Crm.Contracts.Campaigns,
      read_model: :suppressions,
      table: "campaign_suppressions",
      key: :person_id
    }
end
