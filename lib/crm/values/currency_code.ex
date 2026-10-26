defmodule Crm.Values.CurrencyCode do
  @moduledoc "What every currency code keeps: three capital letters, as ISO 4217 writes them."

  use Crm.Domain, value: :currency_code

  @impl true
  def iso_4217(code), do: String.match?(code, ~r/\A[A-Z]{3}\z/)
end
