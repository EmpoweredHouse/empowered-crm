defmodule Crm.Import.Job do
  @moduledoc """
  One run of an account's mail or calendar import, an Oban job on the queue `import`: the
  account's access token (`Crm.Accounts.Tokens`), what the provider gives since the cursor the
  last run kept, recorded (`Crm.Import.Recorder`), then the new cursor. A run that fails keeps the
  old cursor and the failure's kind (`Crm.Import.Sync`), and the next run tries again; a cursor
  the provider says is too old starts the import over. An account disconnected, or one with no
  tokens, has nothing to run.
  """

  use Oban.Worker,
    queue: :import,
    max_attempts: 1,
    unique: [period: 60, keys: [:connected_account_id, :kind]]

  alias Crm.Accounts.{Active, Tokens}

  alias Crm.Import.{
    Contacts,
    GoogleCalendar,
    Gmail,
    History,
    Retry,
    OutlookCalendar,
    OutlookMail,
    Recorder,
    Run,
    Sync
  }

  alias Crm.ReadModels

  import Ecto.Query

  require Logger

  @doc "Queues both imports for a live account, optionally restricted to its current owner."
  @spec enqueue(String.t(), String.t() | :scheduled) :: {:ok, :queued} | {:error, term()}
  def enqueue(id, owner) do
    Active.locked(fn ->
      with {:ok, account} <- Active.fetch(id),
           true <- owner == :scheduled or account.owner_id == owner,
           true <- Tokens.generation(id, account.provider) != nil,
           {:ok, _} <- Oban.insert(new(%{connected_account_id: id, kind: "mail"})),
           {:ok, _} <- Oban.insert(new(%{connected_account_id: id, kind: "calendar"})) do
        {:ok, :queued}
      else
        false -> {:error, :not_connected}
        error -> error
      end
    end)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"connected_account_id" => id, "kind" => kind}})
      when kind in ~w(mail calendar) do
    case Run.begin_attempt(id, String.to_existing_atom(kind)) do
      {:ok, run} -> complete(run, run(run))
      {:error, :not_connected} -> :ok
    end
  end

  # A sibling import can rotate the shared credentials mid-request. Discard
  # the stale response and let Oban start again with a fresh cursor and token.
  defp complete(run, {:error, :not_connected}) do
    case Run.start(run.id, run.kind) do
      {:ok, current} when current.generation != run.generation -> {:snooze, 1}
      _ -> :ok
    end
  end

  defp complete(_run, _result), do: :ok

  defp run(run) do
    case Tokens.access_token(run.id, run.generation) do
      {:ok, token, generation} -> import_items(%{run | generation: generation}, token)
      {:error, reason} -> failed(run, reason)
    end
  end

  defp import_items(run, token) do
    credentials = fn ->
      with {:ok, _} <- Active.locked(fn -> Run.current(run) end), do: {:ok, token}
    end

    result =
      with {:ok, items, next} <- fetch(run.provider, run.kind, credentials, run.cursor),
           {:ok, refs} <- Retry.pending(run),
           :ok <- process(run, items, run.cursor),
           :ok <- retry(run, credentials, refs, items),
           do: Sync.finish(run, next)

    case result do
      {:ok, :saved} -> :ok
      {:error, :expired_cursor} when run.cursor != nil -> restart(run)
      {:error, reason} -> failed(run, reason)
    end
  end

  defp retry(run, credentials, refs, items) do
    seen = items |> Enum.filter(&Retry.readable?/1) |> MapSet.new(& &1.provider_id)

    Enum.reduce_while(refs, :ok, fn ref, result ->
      case attempt(run, credentials, ref, seen) do
        :ok -> {:cont, result}
        {:lookup_failed, reason} -> {:cont, {:error, reason}}
        error -> {:halt, error}
      end
    end)
  end

  defp attempt(run, credentials, ref, seen) do
    case Retry.claim(run, ref) do
      {:ok, true} -> retry_one(run, credentials, ref, seen)
      {:ok, false} -> :ok
      error -> error
    end
  end

  defp retry_one(run, credentials, %{"key" => key}, seen) do
    if key in seen do
      :ok
    else
      case Retry.refetch(run, credentials, key) do
        {:ok, items} -> ingest(run, items)
        {:error, reason} -> lookup_failure(reason)
      end
    end
  end

  defp retry_one(%{cursor: cursor}, _, %{"page" => cursor}, _), do: :ok

  defp retry_one(run, credentials, %{"page" => cursor}, seen) do
    case fetch(run.provider, run.kind, credentials, cursor) do
      {:ok, items, _} ->
        process(run, Enum.reject(items, &(&1.provider_id in seen)), cursor, :replay)

      {:error, reason} ->
        lookup_failure(reason)
    end
  end

  # A lookup failure leaves its reference sealed. Stop account-wide failures
  # before another request, preserving the already persisted delta.
  defp lookup_failure(reason)
       when reason in [:not_connected, :unauthorized, :rate_limited, {:http, 403}],
       do: {:error, reason}

  defp lookup_failure(reason), do: {:lookup_failed, reason}

  defp process(run, items, cursor, mode \\ :delta) do
    {keyed, missing} = Enum.split_with(items, &Retry.readable?/1)

    with :ok <- ingest(run, keyed, mode),
         {:ok, :saved} <- page(run, cursor, missing) do
      :ok
    end
  end

  defp ingest(run, keyed, mode \\ :replay) do
    with :ok <- batches(run, keyed, {:contacts, mode}), do: batches(run, keyed, {:record, mode})
  end

  # Without a key we cannot prove which item a changed page used to contain.
  defp page(_, _, []), do: {:ok, :saved}

  defp page(run, cursor, _missing) do
    Run.write(run, fn account ->
      with :ok <- Retry.remember(run, account, [%{"page" => cursor}]), do: {:ok, :saved}
    end)
  end

  defp restart(run) do
    with {:ok, :saved} <- Sync.done(run, nil),
         {:ok, fresh} <- Run.begin_attempt(run.id, run.kind),
         do: run(fresh)
  end

  defp failed(_run, :not_connected), do: {:error, :not_connected}

  defp failed(run, reason) do
    with {:ok, :saved} <- Sync.failed(run, reason) do
      Logger.warning("import #{run.kind} of account #{run.id} failed: #{Sync.kind_of(reason)}")
    end
  end

  # Match even the first item to contacts discovered in the final batch.
  # Each pass uses the current settings and blocklist under the append lock.
  defp batches(run, items, pass) do
    items
    |> Enum.chunk_every(10)
    |> Enum.reduce_while(:ok, fn batch, :ok ->
      case Run.write(run, &apply_batch(pass, run, &1, batch)) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp apply_batch({pass, mode}, run, account, batch) do
    classified = History.classify(account, run.kind, batch, mode) |> retain_uncertain(run)
    kept = for {item, :keep} <- classified, do: item
    apply_items(pass, run, account, classified, kept)
  end

  # A missing secondary identifier cannot clarify a previous conflict.
  # Mail normalizers fall back to the provider key when Message-ID is absent.
  defp retain_uncertain(classified, run) do
    incomplete = for {item, :keep} <- classified, missing_hint?(item), do: item.provider_id
    held = Retry.unresolved(run, incomplete)

    for {item, action} <- classified do
      {item, if(item.provider_id in held, do: :defer, else: action)}
    end
  end

  defp missing_hint?(item) do
    hint = item[:header_message_id] || item[:ical_uid]
    not is_binary(hint) or String.trim(hint) == "" or hint == item.provider_id
  end

  defp apply_items(:contacts, run, account, _, kept),
    do: contacts(run.kind, account, kept, blocklist(account))

  defp apply_items(:record, run, account, classified, kept) do
    deferred = for {item, :defer} <- classified, do: %{"key" => item.provider_id}

    resolved =
      for {item, action} <- classified, action != :defer, do: %{"key" => item.provider_id}

    repeats = for {item, :repeat} <- classified, do: item
    account = Map.put(account, :import_run, run)
    blocked = blocklist(account)

    with {:ok, count} <- record(run.kind, account, kept, blocked),
         :ok <- Recorder.reconfirm(account, repeats, blocked),
         :ok <- Retry.resolve(run, resolved),
         :ok <- Retry.remember(run, account, deferred) do
      {:ok, count}
    end
  end

  defp fetch(:google, :mail, token, cursor), do: Gmail.fetch(token, cursor)
  defp fetch(:microsoft, :mail, token, cursor), do: OutlookMail.fetch(token, cursor)
  defp fetch(:google, :calendar, token, cursor), do: GoogleCalendar.fetch(token, cursor)
  defp fetch(:microsoft, :calendar, token, cursor), do: OutlookCalendar.fetch(token, cursor)
  defp fetch(_provider, _kind, _token, _cursor), do: {:error, :unsupported_provider}

  defp contacts(:mail, account, messages, blocklist) do
    :ok = Contacts.from_emails(account, Recorder.kept_emails(account, messages, blocklist))
    {:ok, :processed}
  end

  defp contacts(:calendar, account, events, blocklist) do
    :ok = Contacts.from_meetings(account, Recorder.kept_meetings(account, events, blocklist))
    {:ok, :processed}
  end

  defp record(:mail, account, messages, blocklist),
    do: Recorder.emails(account, messages, blocklist)

  defp record(:calendar, account, events, blocklist),
    do: Recorder.meetings(account, events, blocklist)

  defp blocklist(account),
    do:
      from(b in "blocklist", where: b.owner_id == ^account.owner_id, select: b.handle)
      |> ReadModels.repo().all()
end
