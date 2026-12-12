defmodule CrmWeb.AccountConnection do
  @moduledoc """
  The signed-in member's OAuth and manual sync operations. A pending exchange
  belongs to one member and provider. Even a connection opened and closed
  during sign-in changes the snapshot and requires a fresh sign-in.
  """

  alias Crm.Accounts.{Active, ConnectionHistory, Providers, Tokens}
  alias Crm.Import.Job
  alias CrmWeb.ContractCall
  alias EhosContract.{Authorizer, Key, Model, Store}

  @spec sync(ContractCall.as(), String.t()) :: {:ok, :queued} | {:error, term()}
  def sync(as, id) do
    with {:ok, actor} <- ContractCall.actor(as),
         {:ok, rows} <- accounts(actor),
         true <- Enum.any?(rows, &(&1.connected_account_id == id)) do
      Job.enqueue(id, actor.subject)
    else
      _ -> {:error, :not_connected}
    end
  end

  @spec begin_oauth(map(), atom()) :: {:ok, map()} | {:error, term()}
  def begin_oauth(session, provider) do
    with {:ok, actor, _, snapshot} <- inspect_accounts(session, provider) do
      {:ok,
       %{
         "owner" => actor.subject,
         "snapshot" => snapshot,
         "issued_at" => System.system_time(:second)
       }}
    end
  end

  @spec complete(map(), atom(), String.t(), map(), String.t()) ::
          {:ok, :queued} | {:error, term()}
  def complete(session, provider, code, pending, uri) do
    check = fn -> verify(session, provider, pending) end

    with {:ok, result} <- Providers.exchange(provider, code, pending["verifier"], uri, check),
         {:ok, actor} <- ContractCall.actor(session),
         {:ok, id} <- Active.locked(fn -> install(actor, provider, pending, result) end) do
      Job.enqueue(id, pending["owner"])
    end
  end

  defp verify(session, provider, pending) do
    with time when is_integer(time) <- pending["issued_at"],
         true <- (System.system_time(:second) - time) in 0..600,
         {:ok, actor, rows, snapshot} <- inspect_accounts(session, provider),
         true <- actor.subject == pending["owner"] and snapshot == pending["snapshot"] do
      {:ok, actor, rows}
    else
      _ -> {:error, :stale_connection}
    end
  end

  defp accounts(actor),
    do:
      ContractCall.query_result(actor, "crm.connected_accounts_of_member", %{
        owner_id: actor.subject
      })

  defp inspect_accounts(session, provider) do
    with {:ok, actor} <- ContractCall.actor(session),
         :ok <- may_connect(actor),
         true <- Active.intact?(actor.subject),
         {:ok, rows} <- accounts(actor),
         matching = Enum.filter(rows, &(&1.provider == provider)),
         {:ok, snapshot} <- snapshot(actor.subject, provider, matching) do
      {:ok, actor, matching, snapshot}
    else
      _ -> {:error, :not_authorized}
    end
  end

  defp may_connect(actor) do
    model = Model.fetch(Crm.Contracts.Accounts)

    Authorizer.run(actor, %Authorizer.Request{
      kind: :command,
      capability: "crm.connect_account",
      contract: model.module,
      contract_id: model.id,
      version: model.version
    })
  end

  defp snapshot(owner, provider, rows) do
    {openings, _} =
      Store.read_query(Crm.Repo, [
        %{types: ["crm.accounts.connected"], tags: [Key.tag(:owner_id, owner)]}
      ])

    ids =
      for event <- openings,
          event.payload["provider"] == Atom.to_string(provider),
          do: event.payload["connected_account_id"]

    active = MapSet.new(rows, & &1.connected_account_id)
    states = Enum.map(ids, &state(&1, owner, provider, active))

    if MapSet.subset?(active, MapSet.new(ids)) and :invalid not in states do
      {:ok, :crypto.hash(:sha256, :erlang.term_to_binary(states))}
    else
      {:error, :inconsistent}
    end
  end

  defp state(id, owner, provider, active) do
    case ConnectionHistory.read(id) do
      %{closed_at: nil, owner_id: ^owner, provider: ^provider} = h ->
        if id in active and match?({:ok, _}, Active.fetch(id)),
          do: {id, h, Tokens.generation(id, provider)},
          else: :invalid

      %{closed_at: pos, owner_id: ^owner, provider: ^provider} when is_integer(pos) ->
        if id in active, do: :invalid, else: {id, pos}

      _ ->
        :invalid
    end
  end

  defp install(actor, provider, pending, %{handle: handle, tokens: tokens}) do
    with {:ok, ^actor, rows} <- verify(actor, provider, pending),
         matches = Enum.filter(rows, &(String.downcase(&1.handle) == handle)),
         {:ok, id} <- account_id(matches, actor, provider, handle),
         :ok <- Tokens.put(id, provider, tokens) do
      {:ok, id}
    end
  end

  defp account_id([row], _, _, _), do: {:ok, row.connected_account_id}

  defp account_id([], actor, provider, handle) do
    with {:ok, receipt} <-
           ContractCall.command(actor, "crm.connect_account", %{
             provider: provider,
             handle: handle
           }),
         do: {:ok, receipt.identity.connected_account_id}
  end

  defp account_id(_, _, _, _), do: {:error, :ambiguous}
end
