defmodule Crm.Reporting.Setting do
  @moduledoc "The organization’s versioned reporting choice."
  use Crm.Contracts.ReportingCurrency, aggregate: :reporting_setting

  def codes,
    do:
      ~w(EUR USD JPY CZK DKK GBP HUF PLN RON SEK CHF ISK NOK TRY AUD BRL CAD CNY HKD IDR ILS INR KRW MXN MYR NZD PHP SGD THB ZAR)

  @impl true
  def set_reporting_currency(c, s) do
    cond do
      c.reporting_id != "organization" ->
        reject(:organization_reporting_identity)

      c.expected_revision != s.revision ->
        reject(:current_reporting_revision)

      c.currency_code not in codes() ->
        reject(:supported_reporting_currency)

      true ->
        emit(%ReportingCurrencySet{
          reporting_id: c.reporting_id,
          revision: s.revision + 1,
          currency_code: c.currency_code,
          policy_version: 1
        })
    end
  end

  @impl true
  def evolve(s, e), do: %{s | revision: e.revision}
end
