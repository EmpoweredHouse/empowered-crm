defmodule Crm.Reporting.Status do
  @moduledoc "The latest organization choice and independent publication pointer."
  use Crm.Contracts.ReportingCurrency, read_model: :reporting_status
  alias Crm.{ReadModels, Repo}
  import Ecto.Query

  @table %ReadModels{
    contract: Crm.Contracts.ReportingCurrency,
    read_model: :reporting_status,
    table: "reporting_status",
    key: :reporting_id
  }
  @spec matches?(String.t(), String.t(), map()) :: boolean()
  def matches?(id, _, params) do
    query =
      from e in EhosContract.Event,
        where: e.contract == "crm.reporting_currency" and e.command_id == ^id,
        select: e.payload

    case Repo.one(query, log: false) do
      %{"revision" => r, "currency_code" => code, "reporting_id" => target} ->
        params === %{
          "reporting_id" => target,
          "expected_revision" => r - 1,
          "currency_code" => code
        }

      _ ->
        false
    end
  end

  @subscriptions ~w(crm.reporting_currency:read_model:reporting_status crm.reporting_currency:read_model:ecb_tables)
  def ready? do
    not Repo.exists?(
      from s in EhosContract.SubscriptionRecord,
        where: s.name in ^@subscriptions and s.status != "running"
    )
  end

  def current do
    ReadModels.get(@table, "organization") ||
      %{
        reporting_id: "organization",
        revision: 0,
        currency_code: nil,
        policy_version: nil,
        observation_id: nil,
        publication_date: nil,
        delayed: false,
        refresh_failed: false
      }
  end

  def historical(rev) do
    Repo.one(
      from h in "reporting_history",
        where: h.revision == ^rev,
        select: %{currency_code: h.currency, policy_version: h.policy, revision: h.revision}
    )
  end

  @impl true
  def reporting_currency_set(e) do
    Repo.insert_all("reporting_history", [
      %{revision: e.revision, currency: e.currency_code, policy: e.policy_version}
    ])

    update_status(e, [:revision, :currency_code, :policy_version])
  end

  @impl true
  def ecb_reference_rates_observed(e), do: update_status(e, [:publication_date, :observation_id])

  defp update_status(e, fields),
    do: ReadModels.put(@table, Map.merge(current(), ReadModels.take(e, fields)))

  @impl true
  def reset do
    Repo.delete_all("reporting_history")
    ReadModels.reset(@table)
  end
end

defmodule Crm.Reporting.Tables do
  @moduledoc "Canonical evidence retained for replay."
  use Crm.Contracts.ReportingCurrency, read_model: :ecb_tables
  alias Crm.ReadModels
  import Ecto.Query

  defp table,
    do: %ReadModels{
      contract: Crm.Contracts.ReportingCurrency,
      read_model: :ecb_tables,
      table: "ecb_tables",
      key: :observation_id,
      columns: &Map.take(&1, [:digest])
    }

  def get(nil), do: nil
  def get(id), do: ReadModels.get(table(), id)
  def seen?(digest), do: Crm.Repo.exists?(from t in "ecb_tables", where: t.digest == ^digest)
  @impl true
  def ecb_reference_rates_observed(e),
    do:
      ReadModels.put(
        table(),
        ReadModels.take(
          e,
          ~w(observation_id source publication_date retrieved_at format_version canonical_quotes digest corrects_id)a
        )
      )

  @impl true
  def reset, do: ReadModels.reset(table())
end

defmodule Crm.Reporting.Find do
  @moduledoc "The organization singleton, including before the first event."
  use Crm.Contracts.ReportingCurrency, query: :find_reporting_currency
  @impl true
  def find_reporting_currency(_, _) do
    status = Crm.Reporting.Status.current()
    expected = Crm.Reporting.Calendar.expected(EhosContract.Clock.now())

    struct!(Row, %{
      status
      | delayed:
          is_nil(status.publication_date) or Date.before?(status.publication_date, expected),
        refresh_failed: Crm.Reporting.Refresh.failed?()
    })
  end
end
