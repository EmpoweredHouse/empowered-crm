defmodule Crm.Contracts.ReportingCurrency do
  @moduledoc """
  One organization chooses a reporting currency. Until the first choice the
  revision is zero and the currency is unset. Each accepted choice advances
  the revision by one. Neither grant gives access to customer data.

  A scheduled system job reads only https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml
  without customer data, caller URLs or outbound writes. Bound and validate the
  XML, publication date, unique codes and positive exact decimal quotes before
  recording. Serialize imports, skip duplicates and reject date regressions.
  Give each observation a fresh ID. A validated correction links to the latest
  observation for the same date and never overwrites it. In format 1 encode
  quotes as sorted CODE=decimal pairs separated by commas, without redundant
  zeros or exponents. Digest the ISO date, a line feed and those UTF-8 bytes
  with SHA-256 in lowercase hex. Rebuild from the log without fetching rates.

  Retry refreshes. Use the latest valid table and show its publication date.
  Show refresh failure separately. When an expected publication is overdue,
  keep that table with a visible delay warning on affected results, even in
  an outage, without a cutoff. Weekends and TARGET closures alone cause no
  delay. Never replace a valid table on failure or fill gaps from another date.

  Require explicit currency on entry. Policy 1 preserves original amounts and
  currencies, including pipeline and fixed-currency fields. Never guess a
  currency or round inputs. Before aggregation convert each eligible line
  using exact source millionths times the target quote divided by the source
  quote, with EUR at one. Round only that conversion once to the nearest
  millionth, ties to even. Same-currency lines pass through unchanged
  without a table. Missing or unsupported inputs,
  a missing table or required quote for FX, or overflow make the result
  incomplete and withhold the full total. Never mix raw currencies or change
  exact formula arithmetic. Formulas never fetch rates.

  Pin one setting revision, observation when needed and policy across pages.
  Reauthorize all records, fields, metrics and sources before use, including
  breakdown and replay. Respect erasure and restart on incompatible changes.
  Keep opaque source references without customer plaintext. Only confirmed
  orders count for booked value. Open offers remain forecasts.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.reporting_currency"

  aggregate :reporting_setting, "Organization reporting currency" do
    identity(:reporting_id)

    state do
      field(:revision, :integer, default: 0)
    end

    invariant(
      :organization_reporting_identity,
      "Only the fixed reporting_id organization is valid"
    )

    invariant(
      :current_reporting_revision,
      "The expected revision must equal the current revision"
    )

    invariant(
      :supported_reporting_currency,
      "Policy 1 accepts EUR USD JPY CZK DKK GBP HUF PLN RON SEK CHF ISK NOK TRY AUD BRL CAD CNY HKD IDR ILS INR KRW MXN MYR NZD PHP SGD THB ZAR independently of quote availability"
    )

    command :set_reporting_currency, "Choose the organization reporting currency",
      by: :reporting_admin,
      emits: :reporting_currency_set,
      rejects: [
        :organization_reporting_identity,
        :current_reporting_revision,
        :supported_reporting_currency
      ] do
      field(:expected_revision, :integer)
      field(:currency_code, :currency_code)
    end

    event :reporting_currency_set, "Reporting currency chosen" do
      field(:revision, :integer)
      field(:currency_code, :currency_code)
      field(:policy_version, :integer)
    end
  end

  aggregate :ecb_observation, "Immutable ECB reference table" do
    identity(:observation_id)

    event :ecb_reference_rates_observed, "Dated ECB quotes per euro observed",
      recorded_by: :ecb_sync,
      depends_on: :ecb_feed do
      field(:source, :string)
      field(:publication_date, :date)
      field(:retrieved_at, :timestamp)
      field(:format_version, :integer)
      field(:canonical_quotes, :string)
      field(:digest, :string)
      field(:corrects_id, {:id, :ecb_observation}, optional: true)
    end
  end

  read_model :ecb_tables, "Private immutable observations by ID",
    delivery: :in_transaction,
    projects: [:ecb_reference_rates_observed] do
    field(:observation_id, {:id, :ecb_observation})
    field(:source, :string)
    field(:publication_date, :date)
    field(:retrieved_at, :timestamp)
    field(:format_version, :integer)
    field(:canonical_quotes, :string)
    field(:digest, :string)
    field(:corrects_id, {:id, :ecb_observation}, optional: true)
  end

  read_model :reporting_status, "Organization setting and latest valid rate status",
    delivery: :in_transaction,
    projects: [:reporting_currency_set, :ecb_reference_rates_observed] do
    field(:reporting_id, {:id, :reporting_setting})
    field(:revision, :integer)
    field(:currency_code, :currency_code, optional: true)
    field(:policy_version, :integer, optional: true)
    field(:observation_id, {:id, :ecb_observation}, optional: true)
    field(:publication_date, :date, optional: true)
    field(:delayed, :boolean)
    field(:refresh_failed, :boolean)
  end

  query(:find_reporting_currency, "Read the setting, publication date, delay and refresh status",
    reads: :reporting_status,
    by: [:member, :reporting_admin],
    returns: :one
  )

  scenario "another identity cannot create a second setting", actor: :reporting_admin do
    command(:set_reporting_currency, %{
      reporting_id: "other",
      expected_revision: 0,
      currency_code: "PLN"
    })

    rejected(:organization_reporting_identity)
  end

  scenario "revision one cannot replace the unset revision", actor: :reporting_admin do
    command(:set_reporting_currency, %{
      reporting_id: "organization",
      expected_revision: 1,
      currency_code: "PLN"
    })

    rejected(:current_reporting_revision)
  end

  scenario "a well formed unsupported currency cannot initialize reporting",
    actor: :reporting_admin do
    command(:set_reporting_currency, %{
      reporting_id: "organization",
      expected_revision: 0,
      currency_code: "RUB"
    })

    rejected(:supported_reporting_currency)
  end

  scenario "an administrator selects PLN before any quotes arrive", actor: :reporting_admin do
    command(:set_reporting_currency, %{
      reporting_id: "organization",
      expected_revision: 0,
      currency_code: "PLN"
    })

    expect(:reporting_currency_set, %{
      reporting_id: "organization",
      revision: 1,
      currency_code: "PLN",
      policy_version: 1
    })
  end

  scenario "a stale choice cannot overwrite PLN", actor: :reporting_admin do
    given(:reporting_currency_set, %{
      reporting_id: "organization",
      revision: 1,
      currency_code: "PLN",
      policy_version: 1
    })

    command(:set_reporting_currency, %{
      reporting_id: "organization",
      expected_revision: 0,
      currency_code: "EUR"
    })

    rejected(:current_reporting_revision)
  end

  scenario "choosing EUR advances the organization revision", actor: :reporting_admin do
    given(:reporting_currency_set, %{
      reporting_id: "organization",
      revision: 1,
      currency_code: "PLN",
      policy_version: 1
    })

    command(:set_reporting_currency, %{
      reporting_id: "organization",
      expected_revision: 1,
      currency_code: "EUR"
    })

    expect(:reporting_currency_set, %{
      reporting_id: "organization",
      revision: 2,
      currency_code: "EUR",
      policy_version: 1
    })
  end

  scenario "the system records a dated ECB table", actor: :ecb_sync do
    record(:ecb_reference_rates_observed, %{
      observation_id: "table-1",
      source: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml",
      publication_date: "2025-12-30",
      retrieved_at: "2025-12-30T15:00:00Z",
      format_version: 1,
      canonical_quotes: "PLN=4.3,USD=1.075",
      digest: "3b47605943b01c0720548461383d4b93a48354d31e58694e60aabb2b4320d1f5"
    })

    expect(:ecb_reference_rates_observed, %{
      observation_id: "table-1",
      canonical_quotes: "PLN=4.3,USD=1.075",
      digest: "3b47605943b01c0720548461383d4b93a48354d31e58694e60aabb2b4320d1f5"
    })
  end

  scenario "reporting starts unset without a default currency" do
    query(:find_reporting_currency)

    answers(%{
      reporting_id: "organization",
      revision: 0,
      currency_code: nil,
      observation_id: nil,
      publication_date: nil
    })
  end

  scenario "a same date correction changes the table without changing the setting" do
    given(:ecb_reference_rates_observed, %{
      observation_id: "table-1",
      source: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml",
      publication_date: "2025-12-30",
      retrieved_at: "2025-12-30T15:00:00Z",
      format_version: 1,
      canonical_quotes: "PLN=4.3,USD=1.075",
      digest: "3b47605943b01c0720548461383d4b93a48354d31e58694e60aabb2b4320d1f5"
    })

    given(:reporting_currency_set, %{
      reporting_id: "organization",
      revision: 1,
      currency_code: "PLN",
      policy_version: 1
    })

    given(:ecb_reference_rates_observed, %{
      observation_id: "table-2",
      source: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml",
      publication_date: "2025-12-30",
      retrieved_at: "2025-12-30T16:00:00Z",
      format_version: 1,
      canonical_quotes: "PLN=4.2,USD=1.05",
      digest: "16aad18f82591bc6250bc55396fa42d86e1d194aef8202cf84ca3335b708f35c",
      corrects_id: "table-1"
    })

    query(:find_reporting_currency)

    answers(%{
      reporting_id: "organization",
      revision: 1,
      currency_code: "PLN",
      policy_version: 1,
      observation_id: "table-2",
      publication_date: "2025-12-30"
    })
  end
end
