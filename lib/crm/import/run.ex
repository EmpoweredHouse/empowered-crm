defmodule Crm.Import.Run do
  @moduledoc """
  One fetch from a specific cursor and credential generation. Every provider request
  rechecks the run. Every write also takes the same append lock as disconnect.
  """
  alias Crm.Accounts.{Active, ConnectionHistory, Sources, Tokens}
  alias Crm.Import.Sync

  @type t :: %{
          id: String.t(),
          owner: String.t(),
          source: pos_integer(),
          attempt: String.t() | nil,
          provider: atom(),
          kind: atom(),
          cursor: String.t() | nil,
          generation: binary()
        }

  @spec start(String.t(), atom()) :: {:ok, t()} | {:error, :not_connected}
  def start(id, kind) do
    with {:ok, account} <- Active.fetch(id),
         %{position: source} <- Sources.read(id, ConnectionHistory.read(id), kind),
         generation when is_binary(generation) <- Tokens.generation(id, account.provider) do
      {:ok,
       %{
         id: id,
         owner: account.owner_id,
         source: source,
         attempt: nil,
         provider: account.provider,
         kind: kind,
         generation: generation,
         cursor: Sync.cursor(id, kind)
       }}
    else
      _ -> {:error, :not_connected}
    end
  end

  @spec begin_attempt(String.t(), atom()) :: {:ok, t()} | {:error, :not_connected}
  def begin_attempt(id, kind) do
    # A scheduled job dispatched before initial sharing commits has no authority
    # to wait for installation and then import with those new credentials.
    if Tokens.connected?(id), do: claim(id, kind), else: {:error, :not_connected}
  end

  defp claim(id, kind) do
    Active.locked(fn ->
      with {:ok, run} <- start(id, kind) do
        attempt = Ecto.UUID.generate()
        {:ok, :saved} = Sync.claim(run, attempt)
        {:ok, %{run | attempt: attempt}}
      end
    end)
  end

  @spec current(t()) :: {:ok, map()} | {:error, :not_connected}
  def current(run) do
    with {:ok, account} <- Active.fetch(run.id),
         true <- account.provider == run.provider and account.owner_id == run.owner,
         %{position: source} when source == run.source <-
           Sources.read(run.id, ConnectionHistory.read(run.id), run.kind),
         true <- is_nil(run.attempt) or Sync.current?(run),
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
