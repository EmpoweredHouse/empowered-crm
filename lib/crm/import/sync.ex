defmodule Crm.Import.Sync do
  @moduledoc """
  Where each import of an account has got to, and how its last run went, in `import_syncs`:
  operational state, shown on the settings page, never a business fact. A failure is kept by its
  kind alone, never with what the provider answered.
  """

  import Ecto.Query

  alias Crm.Repo
  alias Crm.Import.Run

  @doc "The cursor the import of `kind` (`:mail`, `:calendar`) of the account goes on from."
  @spec cursor(String.t(), atom()) :: String.t() | nil
  def cursor(account_id, kind),
    do: Repo.one(from(s in query(account_id, kind), select: s.cursor))

  @spec claim(Run.t(), String.t()) :: {:ok, :saved}
  def claim(run, attempt), do: put(run.id, run.kind, %{attempt_id: attempt})

  @spec current?(Run.t()) :: boolean()
  def current?(run),
    do: Repo.one(from(s in query(run.id, run.kind), select: s.attempt_id)) == run.attempt

  @spec finish(Run.t(), String.t() | nil) :: {:ok, :saved} | {:error, term()}
  def finish(%{attempt: attempt} = run, cursor) when is_binary(attempt) do
    Run.write(run, fn _ ->
      with :ok <- Crm.Import.Evidence.complete(run), do: save(run, cursor)
    end)
  end

  @doc "Records a run that got to `cursor`."
  @spec done(Run.t(), String.t() | nil) :: {:ok, :saved} | {:error, term()}
  def done(run, cursor) do
    Run.write(run, fn _ -> save(run, cursor) end)
  end

  defp save(run, cursor) do
    put(run.id, run.kind, %{
      cursor: cursor,
      attempt_id: nil,
      synced_at: DateTime.utc_now(),
      failure: nil,
      failures: 0
    })
  end

  @doc "Records a run that failed, by the failure's kind."
  @spec failed(Run.t(), term()) :: {:ok, :saved} | {:error, term()}
  def failed(run, reason) do
    Run.write(run, fn _ ->
      failures = Repo.one(from(s in query(run.id, run.kind), select: s.failures)) || 0

      put(run.id, run.kind, %{
        cursor: run.cursor,
        attempt_id: nil,
        failed_at: DateTime.utc_now(),
        failure: kind_of(reason),
        failures: failures + 1
      })
    end)
  end

  @doc "How the account's imports stand, by kind."
  @spec status(String.t()) :: %{atom() => map()}
  def status(account_id) do
    from(s in "import_syncs",
      where: s.connected_account_id == ^account_id,
      select:
        {s.kind,
         %{
           synced_at: s.synced_at,
           failed_at: s.failed_at,
           failure: s.failure,
           failures: s.failures
         }}
    )
    |> Repo.all()
    |> Map.new(fn {kind, status} -> {String.to_existing_atom(kind), status} end)
  end

  @doc "Operational health for a viewer's channels. Parked work still counts."
  @spec coverage([String.t()], atom()) :: map()
  def coverage([], _), do: %{}

  def coverage(ids, channel) do
    kind = to_string(channel)
    pending = from r in "import_retries", where: r.kind == ^kind, select: r.connected_account_id

    query =
      from a in "connected_accounts",
        join: t in "provider_tokens",
        on:
          t.connected_account_id == a.connected_account_id and
            t.provider == fragment("?->>'provider'", a.data),
        left_join: s in "import_syncs",
        on: s.connected_account_id == a.connected_account_id and s.kind == ^kind,
        where: a.connected_account_id in ^ids,
        select:
          {a.connected_account_id,
           %{
             synced: not is_nil(s.synced_at),
             pending:
               not is_nil(s.failure) or not is_nil(s.attempt_id) or
                 a.connected_account_id in subquery(pending)
           }}

    Map.new(Repo.all(query, log: false))
  end

  defp put(account_id, kind, fields) do
    row = Map.merge(%{connected_account_id: account_id, kind: Atom.to_string(kind)}, fields)

    Repo.insert_all("import_syncs", [row],
      on_conflict: {:replace, Map.keys(fields)},
      conflict_target: [:connected_account_id, :kind]
    )

    {:ok, :saved}
  end

  defp query(account_id, kind),
    do:
      from(s in "import_syncs",
        where: s.connected_account_id == ^account_id and s.kind == ^Atom.to_string(kind)
      )

  @doc "A failure's kind, as it is kept and logged: never what the provider answered."
  def kind_of({kind, _detail}) when is_atom(kind), do: Atom.to_string(kind)
  def kind_of(kind) when is_atom(kind), do: Atom.to_string(kind)
  def kind_of(_other), do: "failed"
end
