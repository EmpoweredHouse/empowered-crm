defmodule Crm.Reporting.Import do
  @moduledoc "Serialize the comparison and append, including corrections for the same publication."
  alias Crm.Reporting.{Feed, Status, Tables}
  alias Crm.Contracts.ReportingCurrency
  alias ReportingCurrency.Events.EcbReferenceRatesObserved
  alias Crm.Repo

  @spec ingest(binary(), DateTime.t()) :: {:ok, atom()} | {:error, atom()}
  def ingest(body, now) do
    with {:ok, attrs} <- Feed.parse(body, now) do
      Repo.transact(fn ->
        :ok = EhosContract.Store.lock(Repo)

        if Status.ready?(),
          do: compare(attrs, Tables.get(Status.current().observation_id)),
          else: {:error, :rebuilding}
      end)
    end
  end

  defp compare(attrs, last) do
    cond do
      last && Date.before?(attrs.publication_date, last.publication_date) ->
        {:error, :regression}

      last && last.digest == attrs.digest ->
        {:ok, :duplicate}

      last &&
          (Tables.seen?(attrs.digest) or
             not DateTime.after?(attrs.retrieved_at, last.retrieved_at)) ->
        {:error, :superseded}

      true ->
        append(attrs, last)
    end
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
           idempotency_key: attrs.digest
         ) do
      {:ok, _} -> {:ok, :recorded}
      _ -> {:error, :record_failed}
    end
  end
end
