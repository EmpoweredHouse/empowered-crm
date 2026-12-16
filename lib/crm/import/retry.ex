defmodule Crm.Import.Retry do
  @moduledoc """
  A bounded round-robin retry of unresolved items. Only owner-sealed lookup
  references survive a run. A missing item key requires the page's starting
  cursor instead. Disconnect cascades from the credential row.
  """
  import Ecto.Query
  alias Crm.Import.{Gmail, GoogleCalendar, Http, Ids, OutlookCalendar, OutlookMail, Run}
  alias Crm.Repo
  alias EhosContract.Personal

  @limit 3

  @spec pending(Run.t()) :: {:ok, [map()]} | {:error, term()}
  def pending(run) do
    Run.write(run, fn account ->
      subject = {:workspace_member, account.owner_id}

      rows =
        Repo.all(
          from r in eligible(run),
            order_by: [r.checked_at, r.digest],
            limit: 10,
            select: {r.digest, r.reference}
        )

      open = Personal.opener(Personal.for_reading(Repo, [subject]), context(run))

      retries =
        for {digest, sealed} <- rows, {:ok, ref} <- [open.(digest, subject, sealed)], do: ref

      {:ok, retries}
    end)
  end

  defp eligible(run), do: from(r in query(run), where: r.attempts < @limit)

  # Reserve only the next attempt, under the same lock as disconnect. A
  # concurrent run may already have resolved or parked it since selection.
  @spec claim(Run.t(), map()) :: {:ok, boolean()} | {:error, term()}
  def claim(run, ref) do
    Run.write(run, fn _ ->
      {count, _} =
        Repo.update_all(from(r in eligible(run), where: r.digest == ^digest(run, ref)),
          inc: [attempts: 1],
          set: [checked_at: DateTime.utc_now()]
        )

      {:ok, count == 1}
    end)
  end

  @spec unresolved(Run.t(), [String.t()]) :: MapSet.t()
  def unresolved(_, []), do: MapSet.new()

  def unresolved(run, keys) do
    keyed = Map.new(keys, &{digest(run, %{"key" => &1}), &1})

    from(r in query(run), where: r.digest in ^Map.keys(keyed), select: r.digest)
    |> Repo.all()
    |> MapSet.new(&Map.fetch!(keyed, &1))
  end

  @spec readable?(map()) :: boolean()
  def readable?(%{provider_id: key}) when is_binary(key),
    do: String.trim(key) not in ["", ".", ".."]

  def readable?(_), do: false

  @spec remember(Run.t(), map(), [map()]) :: :ok | {:error, :subject_erased}
  def remember(_, _, []), do: :ok

  def remember(run, account, refs) do
    subject = {:workspace_member, account.owner_id}
    prepared = Personal.prepare(Repo, [subject])

    with {:ok, keys} <- Personal.for_writing(Repo, prepared) do
      insert(run, subject, refs, keys)
    end
  end

  defp insert(run, subject, refs, keys) do
    seal = Personal.sealer(keys, context(run))

    rows =
      for ref <- Enum.uniq(refs) do
        digest = digest(run, ref)

        %{
          connected_account_id: run.id,
          kind: to_string(run.kind),
          digest: digest,
          reference: seal.(digest, subject, ref),
          checked_at: DateTime.utc_now()
        }
      end

    Repo.insert_all("import_retries", rows, on_conflict: :nothing)
    :ok
  end

  @spec resolve(Run.t(), [map()]) :: :ok
  def resolve(_, []), do: :ok

  def resolve(run, refs) do
    digests = Enum.map(refs, &digest(run, &1))
    Repo.delete_all(from(r in query(run), where: r.digest in ^digests))
    :ok
  end

  defp context(run), do: "crm.import.#{run.kind}.#{run.id}"
  defp digest(run, ref), do: Ids.of("retry", context(run), Jason.encode!(ref))

  defp query(run),
    do:
      from(r in "import_retries",
        where: r.connected_account_id == ^run.id and r.kind == ^to_string(run.kind)
      )

  @spec refetch(Run.t(), Http.credentials(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def refetch(run, credentials, key) do
    path = URI.encode(key, &URI.char_unreserved?/1)
    {urls, params, headers, module} = lookup(run.provider, run.kind, path)

    Enum.find_value(urls, {:ok, []}, fn url ->
      case Http.get(credentials, url, params, headers) do
        {:ok, %{"id" => ^key} = body} -> {:ok, normalize(module, body)}
        {:error, :expired_cursor} -> nil
        {:error, _} = error -> error
        _ -> {:ok, []}
      end
    end)
  end

  defp normalize(module, body) do
    case module.normalize(body) do
      %{draft: true} -> []
      item -> [item]
    end
  end

  defp lookup(:google, :mail, path),
    do:
      {["https://gmail.googleapis.com/gmail/v1/users/me/messages/" <> path], [format: "full"], [],
       Gmail}

  defp lookup(:google, :calendar, path),
    do:
      {["https://www.googleapis.com/calendar/v3/calendars/primary/events/" <> path], [], [],
       GoogleCalendar}

  defp lookup(:microsoft, :mail, path) do
    urls =
      for folder <- ~w(inbox sentitems),
          do: "https://graph.microsoft.com/v1.0/me/mailFolders/#{folder}/messages/" <> path

    {urls, [{"$select", OutlookMail.selection()}],
     [{"prefer", ~s(outlook.body-content-type="text")}], OutlookMail}
  end

  defp lookup(:microsoft, :calendar, path),
    do:
      {["https://graph.microsoft.com/v1.0/me/calendar/events/" <> path], [],
       [{"prefer", ~s(outlook.timezone="UTC")}], OutlookCalendar}
end
