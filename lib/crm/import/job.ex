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

  alias Crm.Accounts.{ConnectedAccountsTable, Tokens}
  alias Crm.Import.{Contacts, GoogleCalendar, Gmail, OutlookCalendar, OutlookMail, Recorder, Sync}
  alias Crm.ReadModels

  import Ecto.Query

  require Logger

  @doc "Queues a run of the account's import of `kind`, `\"mail\"` or `\"calendar\"`."
  def enqueue(account_id, kind) when kind in ~w(mail calendar),
    do: Oban.insert(new(%{connected_account_id: account_id, kind: kind}))

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"connected_account_id" => id, "kind" => kind}}) do
    kind = String.to_existing_atom(kind)

    with %{} = account <- ReadModels.get(ConnectedAccountsTable.table(), id),
         true <- Tokens.connected?(id) do
      run(account, kind)
    else
      _gone -> :ok
    end
  end

  defp run(account, kind) do
    id = account.connected_account_id
    cursor = Sync.cursor(id, kind)

    result =
      with {:ok, token} <- Tokens.access_token(id),
           {:ok, items, next} <- fetch(account.provider, kind, token, cursor),
           {:ok, _count} <- record(kind, account, items) do
        {:ok, next}
      end

    case result do
      {:ok, next} ->
        Sync.done(id, kind, next)

      # Started over in this run: a job queued from here would be the same as this one, which
      # still runs, and Oban would drop it.
      {:error, :expired_cursor} when cursor != nil ->
        Sync.done(id, kind, nil)
        run(account, kind)

      {:error, reason} ->
        Logger.warning("import #{kind} of account #{id} failed: #{Sync.kind_of(reason)}")
        Sync.failed(id, kind, reason)
    end
  end

  defp fetch(:google, :mail, token, cursor), do: Gmail.fetch(token, cursor)
  defp fetch(:microsoft, :mail, token, cursor), do: OutlookMail.fetch(token, cursor)
  defp fetch(:google, :calendar, token, cursor), do: GoogleCalendar.fetch(token, cursor)
  defp fetch(:microsoft, :calendar, token, cursor), do: OutlookCalendar.fetch(token, cursor)
  defp fetch(_provider, _kind, _token, _cursor), do: {:error, :unsupported_provider}

  # The contacts first, so that what is recorded names the people it created.
  defp record(:mail, account, messages) do
    blocklist = blocklist(account)
    :ok = Contacts.from_emails(account, Recorder.kept_emails(account, messages, blocklist))
    Recorder.emails(account, messages, blocklist)
  end

  defp record(:calendar, account, events) do
    blocklist = blocklist(account)
    :ok = Contacts.from_meetings(account, Recorder.kept_meetings(account, events, blocklist))
    Recorder.meetings(account, events, blocklist)
  end

  defp blocklist(account),
    do:
      from(b in "blocklist", where: b.owner_id == ^account.owner_id, select: b.handle)
      |> ReadModels.repo().all()
end
