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
    case Run.start(id, String.to_existing_atom(kind)) do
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
           :ok <- batches(run, items, &contacts/4),
           :ok <- batches(run, items, &record/4),
           do: {:ok, next}

    case result do
      {:ok, next} -> Sync.done(run, next)
      {:error, :expired_cursor} when run.cursor != nil -> restart(run)
      {:error, reason} -> failed(run, reason)
    end
  end

  defp restart(run) do
    with {:ok, :saved} <- Sync.done(run, nil), do: run(%{run | cursor: nil})
  end

  defp failed(_run, :not_connected), do: {:error, :not_connected}

  defp failed(run, reason) do
    with {:ok, :saved} <- Sync.failed(run, reason) do
      Logger.warning("import #{run.kind} of account #{run.id} failed: #{Sync.kind_of(reason)}")
    end
  end

  # Match even the first item to contacts discovered in the final batch.
  # Each pass uses the current settings and blocklist under the append lock.
  defp batches(run, items, apply_batch) do
    items
    |> Enum.chunk_every(10)
    |> Enum.reduce_while(:ok, fn batch, :ok ->
      case Run.write(run, &apply_batch.(run.kind, &1, batch, blocklist(&1))) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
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
