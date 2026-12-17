defmodule Crm.Companies.CompaniesTable do
  @moduledoc """
  The read model `companies`: one row per company, as Twenty's company table holds it, its
  domain beside it for the rule that two active companies never share one (`Crm.Supplier`).
  """

  use Crm.Contracts.Companies, read_model: :companies

  alias Crm.Companies.DomainName
  alias Crm.ReadModels

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Companies,
      read_model: :companies,
      table: "companies",
      key: :company_id,
      columns: &columns/1
    }

  @spec active_ids([String.t()]) :: MapSet.t()
  def active_ids(ids) do
    import Ecto.Query

    query =
      from c in "companies",
        where: c.company_id in ^ids and c.deleted == false,
        select: c.company_id

    MapSet.new(ReadModels.repo().all(query, log: false))
  end

  defp columns(row),
    do: %{
      name: row.name,
      domain: DomainName.of(row.domain_name),
      account_owner_id: row.account_owner_id,
      deleted: row.deleted_at != nil
    }

  @impl true
  def added(%Added{} = event) do
    at = ReadModels.at(event)

    ReadModels.put(
      table(),
      ReadModels.take(event, [:company_id, :account_owner_id | Crm.Companies.Company.details()])
      |> Map.merge(%{added_at: at, changed_at: at, deleted_at: nil})
    )
  end

  @impl true
  def details_changed(%DetailsChanged{} = event) do
    change(event, ReadModels.take(event, Crm.Companies.Company.details()))
  end

  @impl true
  def account_owner_assigned(%AccountOwnerAssigned{} = event),
    do: change(event, %{account_owner_id: event.account_owner_id})

  @impl true
  def deleted(%Deleted{} = event), do: change(event, %{deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, %{deleted_at: nil})

  @impl true
  def destroyed(%Destroyed{} = event), do: ReadModels.delete(table(), event.company_id)

  @impl true
  def reset, do: ReadModels.reset(table())

  defp change(event, changes) do
    ReadModels.update(table(), event.company_id, fn row ->
      row |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end
