defmodule CrmWeb.AccountConnection do
  @moduledoc """
  The signed-in member's OAuth and manual sync operations. A pending exchange
  belongs to one member and provider. Even a connection opened and closed
  during sign-in changes the snapshot and requires a fresh sign-in.
  """

  alias Crm.Accounts.{Active, ConnectionHistory, Providers, Sources, Tokens}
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

  @spec begin_oauth(map(), atom(), map()) :: {:ok, map()} | {:error, term()}
  def begin_oauth(session, provider, params) do
    intent = Map.take(params, ~w(target mail calendar reauthorize))

    with {:ok, actor, rows, snapshot} <- inspect_accounts(session, provider),
         :ok <- authorize(actor, rows, intent) do
      {:ok,
       %{
         "owner" => actor.subject,
         "provider" => Atom.to_string(provider),
         "snapshot" => snapshot,
         "intent" => intent,
         "keys" =>
           Map.new(
             ~w(crm.connect_account crm.configure_mail crm.configure_calendar),
             &{&1, Ecto.UUID.generate()}
           ),
         "state" => Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false),
         "verifier" => Providers.verifier(),
         "issued_at" => System.system_time(:second)
       }}
    end
  end

  defp authorize(
         actor,
         rows,
         %{"target" => target, "mail" => mail, "calendar" => calendar} = intent
       )
       when map_size(intent) == 3 and is_binary(target) and
              mail in ~w(metadata subject share_everything) and
              calendar in ~w(metadata share_everything) do
    with :ok <- may(actor, "crm.configure_mail"),
         :ok <- may(actor, "crm.configure_calendar") do
      if target == "new" or target?(rows, target, false), do: :ok, else: {:error, :invalid_target}
    end
  end

  defp authorize(_, rows, %{"reauthorize" => id} = intent)
       when map_size(intent) == 1 and is_binary(id) do
    if target?(rows, id, true), do: :ok, else: {:error, :invalid_target}
  end

  defp authorize(_, _, _), do: {:error, :invalid_selection}

  defp target?(rows, id, connected?) do
    Enum.any?(rows, &(&1.connected_account_id == id)) and Tokens.connected?(id) == connected?
  end

  @spec complete(map(), atom(), String.t(), map(), String.t()) ::
          {:ok, :queued} | {:error, term()}
  def complete(session, provider, code, pending, uri) do
    check = fn -> verify(session, provider, pending) end

    with {:ok, result} <- Providers.exchange(provider, code, pending["verifier"], uri, check),
         {:ok, actor} <- ContractCall.actor(session),
         {:ok, id} <- Active.locked(fn -> install(actor, provider, pending, result) end) do
      enqueue(id, pending["owner"])
    end
  end

  # Installation already committed. A scheduling failure must not prompt a second connection.
  defp enqueue(id, owner) do
    case Job.enqueue(id, owner) do
      {:ok, :queued} -> {:ok, :queued}
      {:error, _} -> {:error, :sync_not_queued}
    end
  end

  defp verify(session, provider, pending) do
    with time when is_integer(time) <- pending["issued_at"],
         true <- (System.system_time(:second) - time) in 0..600,
         true <- pending["provider"] == Atom.to_string(provider),
         state when is_binary(state) and byte_size(state) == 32 <- pending["state"],
         verifier when is_binary(verifier) and byte_size(verifier) == 64 <- pending["verifier"],
         {:ok, actor, rows, snapshot} <- inspect_accounts(session, provider),
         true <- actor.subject == pending["owner"] and snapshot == pending["snapshot"],
         :ok <- authorize(actor, rows, pending["intent"]) do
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
         :ok <- may(actor, "crm.connect_account"),
         true <- Active.intact?(actor.subject),
         {:ok, rows} <- accounts(actor),
         matching = Enum.filter(rows, &(&1.provider == provider)),
         {:ok, snapshot} <- snapshot(actor.subject, provider, matching) do
      {:ok, actor, matching, snapshot}
    else
      _ -> {:error, :not_authorized}
    end
  end

  defp may(actor, capability) do
    model = Model.fetch(Crm.Contracts.Accounts)

    Authorizer.run(actor, %Authorizer.Request{
      kind: :command,
      capability: capability,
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

  defp install(actor, provider, pending, %{handle: handle, tokens: tokens, sources: sources}) do
    with {:ok, ^actor, rows} <- verify(actor, provider, pending),
         matches = Enum.filter(rows, &(String.downcase(&1.handle) == handle)),
         {:ok, id} <- prepare(matches, actor, provider, handle, pending),
         :ok <-
           Sources.install(
             id,
             actor.subject,
             provider,
             sources,
             Map.has_key?(pending["intent"], "reauthorize")
           ),
         :ok <- Tokens.put(id, provider, tokens) do
      {:ok, id}
    end
  end

  defp prepare([%{connected_account_id: id}], _, _, _, %{"intent" => %{"reauthorize" => id}}),
    do: {:ok, id}

  defp prepare([], actor, provider, handle, %{"intent" => %{"target" => "new"}} = pending) do
    with {:ok, id} <-
           submit(actor, "crm.connect_account", %{provider: provider, handle: handle}, pending),
         {:ok, row} <- Active.fetch(id) do
      configure(actor, row, pending)
    end
  end

  defp prepare(
         [%{connected_account_id: id} = row],
         actor,
         _,
         _,
         %{"intent" => %{"target" => id}} = pending
       ),
       do: configure(actor, row, pending)

  defp prepare(_, _, _, _, _), do: {:error, :account_mismatch}

  defp configure(actor, row, pending) do
    id = row.connected_account_id

    mail = %{
      connected_account_id: id,
      visibility: pending["intent"]["mail"],
      contact_policy: row.mail_contact_policy,
      exclude_non_professional_emails: row.exclude_non_professional_emails,
      exclude_group_emails: row.exclude_group_emails
    }

    calendar = %{
      connected_account_id: id,
      visibility: pending["intent"]["calendar"],
      contact_policy: row.calendar_contact_policy,
      exclude_private_events: row.exclude_private_events
    }

    with {:ok, ^id} <- submit(actor, "crm.configure_mail", mail, pending),
         {:ok, ^id} <- submit(actor, "crm.configure_calendar", calendar, pending),
         {:ok, saved} <- Active.fetch(id),
         true <- Atom.to_string(saved.mail_visibility) == mail.visibility,
         true <- Atom.to_string(saved.calendar_visibility) == calendar.visibility do
      {:ok, id}
    else
      {:error, _} = error -> error
      _ -> {:error, :settings_mismatch}
    end
  end

  # Unlike a standalone form, a completed exchange always changes the snapshot.
  # A duplicate receipt here cannot prove that this selection was applied.
  defp submit(actor, name, input, pending) do
    case ContractCall.command(actor, name, input, pending["keys"][name]) do
      {:ok, %{duplicate: false, identity: %{connected_account_id: id}}} -> {:ok, id}
      {:ok, _} -> {:error, :stale_connection}
      error -> error
    end
  end
end
