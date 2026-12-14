defmodule Crm.Reporting.Import do
  @moduledoc "Serialize the comparison and append, including corrections for the same publication."
  alias Crm.Reporting.{Feed, Status, Tables}
  alias Crm.Contracts.ReportingCurrency
  alias ReportingCurrency.Events.EcbReferenceRatesObserved
  alias Crm.Repo
  import Ecto.Query

  # Establish a common order across workers without holding the store lock over HTTP.
  @spec fetch(module()) :: {:ok, atom()} | {:error, atom()}
  def fetch(client) do
    request = Ecto.UUID.generate()
    mark(:request_id, request)
    started = EhosContract.Clock.now()
    with {:ok, body} <- client.fetch(), do: ingest(body, started, request)
  end

  @spec ingest(binary(), DateTime.t()) :: {:ok, atom()} | {:error, atom()}
  def ingest(body, now), do: ingest(body, now, nil)

  defp ingest(body, now, request) do
    with {:ok, attrs} <- Feed.parse(body, now) do
      Repo.transact(fn ->
        :ok = EhosContract.Store.lock(Repo)

        if Status.ready?(),
          do: compare(attrs, Tables.get(Status.current().observation_id), request),
          else: {:error, :rebuilding}
      end)
    end
  end

  defp mark(key, value) do
    Repo.insert_all("ecb_fetches", [%{:source => Feed.source(), key => value}],
      on_conflict: {:replace, [key]},
      conflict_target: :source
    )
  end

  defp compare(attrs, last, request) do
    fetch =
      Repo.one(
        from f in "ecb_fetches",
          where: f.source == ^attrs.source,
          lock: "FOR UPDATE",
          select: %{request: f.request_id, at: type(f.validated_at, :utc_datetime_usec)}
      )

    at = attrs.retrieved_at

    cond do
      request && fetch.request != request ->
        {:error, :superseded}

      last && Date.before?(attrs.publication_date, last.publication_date) ->
        {:error, :regression}

      last && last.digest == attrs.digest ->
        if newer?(at, last, fetch), do: mark(:validated_at, at)
        {:ok, :duplicate}

      not newer?(at, last, fetch) ->
        {:error, :superseded}

      true ->
        mark(:validated_at, at)
        append(attrs, last)
    end
  end

  # A validated duplicate closes the window for earlier in-flight corrections too.
  defp newer?(at, last, fetch) do
    (is_nil(last) or DateTime.after?(at, last.retrieved_at)) and
      (is_nil(fetch) or is_nil(fetch.at) or DateTime.after?(at, fetch.at))
  end

  defp append(attrs, last) do
    prior = if last && last.publication_date == attrs.publication_date, do: last.observation_id

    event =
      struct!(
        EcbReferenceRatesObserved,
        Map.merge(attrs, %{observation_id: Ecto.UUID.generate(), corrects_id: prior})
      )

    case EhosContract.record(ReportingCurrency, event,
           actor: EhosContract.Actor.system(:ecb_sync),
           idempotency_key: Enum.join(["ecb", prior, attrs.digest], ":")
         ) do
      {:ok, _} -> {:ok, :recorded}
      _ -> {:error, :record_failed}
    end
  end
end
