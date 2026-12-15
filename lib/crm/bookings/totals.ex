defmodule Crm.Bookings.Totals do
  @moduledoc "Coverage and native line amounts alongside the reporting sum of complete companies."
  use Crm.Contracts.Bookings, query: :company_abv_totals
  alias Crm.Companies.Totals
  alias Crm.Reporting.Conversion

  @impl true
  def company_abv_totals(p, %{actor: actor}) do
    Crm.ReadModels.consistent(fn ->
      with true <- Crm.Bookings.allowed?(actor, "crm.company_abv_totals"),
           false <- p.in_trash == true,
           {:ok, companies} <- Totals.select(p, actor),
           {:ok, context, rows} <- Crm.Bookings.Abv.portfolio(actor, companies),
           do: Totals.summaries(rows, p.group_by, &summary(&1, &2, context)),
           else: (_ -> [])
    end)
  end

  defp summary(key, rows, %{date: date, status: status}) do
    known = for %{state: :known, amount: n} <- rows, do: n
    unknown = Enum.count(rows, &(&1.state == :unknown))
    sum = Conversion.sum(known)
    lines = Enum.flat_map(rows, & &1.lines)
    {amounts, overflow} = Totals.buckets(Enum.filter(lines, &is_integer(&1.amount_micros)))

    missing =
      overflow != [] or Enum.any?(rows, & &1.missing) or
        Enum.any?(lines, &(&1.amount_micros == :incomplete))

    fx =
      is_binary(status.currency_code) and
        Enum.any?(lines, &(&1.currency_code != status.currency_code))

    state =
      cond do
        unknown == length(rows) -> :unknown
        length(known) == length(rows) and is_integer(sum) and not missing -> :known
        true -> :incomplete
      end

    struct!(
      Row,
      Map.merge(key, %{
        state: state,
        company_count: length(rows),
        known_count: length(known),
        unknown_count: unknown,
        incomplete_count: length(rows) - unknown - length(known),
        as_of: date,
        source_by_currency: amounts,
        source_incomplete: missing,
        currency_code: status.currency_code,
        publication_date: if(fx, do: status.publication_date),
        delayed: fx and status.delayed,
        refresh_failed: fx and status.refresh_failed,
        total_micros: if(state == :known, do: sum),
        known_subtotal_micros: if(state == :incomplete and is_integer(sum), do: sum)
      })
    )
  end
end
