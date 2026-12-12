defmodule Crm.Accounts.Active do
  @moduledoc """
  Operational checks for live connections. Writes serialize with disconnect
  on the engine's append lock. Never hold it while waiting for the provider.
  """

  alias Crm.Accounts.{ConnectedAccountsTable, ConnectionHistory}
  alias Crm.Repo
  alias EhosContract.{Personal, Store}

  @spec locked((-> {:ok, term()} | {:error, term()})) :: {:ok, term()} | {:error, term()}
  def locked(fun) do
    Repo.transact(fn ->
      :ok = Store.lock(Repo)
      fun.()
    end)
  end

  @spec fetch(String.t()) :: {:ok, map()} | {:error, :not_connected}
  def fetch(id) do
    with %{connected_account_id: ^id, owner_id: owner, provider: provider, handle: handle} = row
         when provider in [:google, :microsoft] and is_binary(handle) <-
           ConnectedAccountsTable.operational(id),
         true <- String.trim(handle) != "",
         %{closed_at: nil, owner_id: ^owner, provider: ^provider, mail: mail, calendar: calendar}
         when is_map(mail) and is_map(calendar) <- ConnectionHistory.read(id),
         true <- matches?(row, mail) and matches?(row, calendar),
         true <- intact?(owner) do
      {:ok, row}
    else
      _ -> {:error, :not_connected}
    end
  end

  @spec intact?(String.t()) :: boolean()
  def intact?(owner),
    do:
      String.trim(owner) != "" and
        MapSet.size(Personal.erased_among(Repo, [{:workspace_member, owner}])) == 0

  defp matches?(row, settings), do: Map.take(row, Map.keys(settings)) == settings
end
