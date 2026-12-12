defmodule Crm.Import.Run do
  @moduledoc """
  One fetch from a specific cursor and credential generation. Every provider request
  rechecks the run. Every write also takes the same append lock as disconnect.
  """
  alias Crm.Accounts.{Active, ConnectionHistory, Sources, Tokens}
  alias Crm.Import.Sync

  @type t :: %{
          id: String.t(),
          provider: atom(),
          kind: atom(),
          cursor: String.t() | nil,
          generation: binary()
        }

  @spec start(String.t(), atom()) :: {:ok, t()} | {:error, :not_connected}
  def start(id, kind) do
    with {:ok, account} <- Active.fetch(id),
         %{} <- Sources.read(id, ConnectionHistory.read(id), kind),
         generation when is_binary(generation) <- Tokens.generation(id, account.provider) do
      {:ok,
       %{
         id: id,
         provider: account.provider,
         kind: kind,
         generation: generation,
         cursor: Sync.cursor(id, kind)
       }}
    else
      _ -> {:error, :not_connected}
    end
  end

  @spec current(t()) :: {:ok, map()} | {:error, :not_connected}
  def current(run) do
    with {:ok, account} <- Active.fetch(run.id),
         true <- account.provider == run.provider,
         true <- Sync.cursor(run.id, run.kind) == run.cursor,
         true <- Tokens.generation(run.id, run.provider) == run.generation do
      {:ok, account}
    else
      _ -> {:error, :not_connected}
    end
  end

  @spec write(t(), (map() -> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def write(run, fun) do
    Active.locked(fn ->
      with {:ok, account} <- current(run), do: fun.(account)
    end)
  end
end
