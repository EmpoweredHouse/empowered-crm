defmodule Crm.Reporting.Conversion do
  @moduledoc "Policy one. Quotes share an integer scale and only the final line is rounded."
  @max 9_223_372_036_854_775_807
  @scale 1_000_000_000_000
  def quotes(nil), do: %{}

  def quotes(%{format_version: 1, canonical_quotes: pairs}) do
    pairs
    |> String.split(",")
    |> Map.new(fn pair ->
      [code, value] = String.split(pair, "=")
      %Decimal{coef: coef, exp: exp} = Decimal.new(value)
      {code, coef * Integer.pow(10, 12 + exp)}
    end)
    |> Map.put("EUR", @scale)
  end

  @spec line(term(), binary(), map()) :: integer() | :incomplete
  def line(value, target, quotes) do
    case compute(value, target, quotes) do
      n when is_integer(n) -> n
      _ -> :incomplete
    end
  end

  @spec compute(term(), binary(), map()) ::
          integer() | :missing_amount | :unsupported | :missing_quote | :overflow
  def compute(%{amount_micros: n, currency_code: source}, target, quotes) when is_integer(n) do
    cond do
      target not in Crm.Reporting.Setting.codes() or source not in Crm.Reporting.Setting.codes() ->
        :unsupported

      n not in (-@max - 1)..@max//1 ->
        :overflow

      source == target ->
        n

      quotes[source] && quotes[target] ->
        rounded(n * quotes[target], quotes[source])

      true ->
        :missing_quote
    end
  end

  def compute(_, _, _), do: :missing_amount

  defp rounded(n, d) do
    q = div(abs(n), d)
    r = 2 * rem(abs(n), d)
    magnitude = if r > d or (r == d and rem(q, 2) == 1), do: q + 1, else: q
    bounded(if n < 0, do: -magnitude, else: magnitude)
  end

  defp bounded(n) when n in (-@max - 1)..@max//1, do: n
  defp bounded(_), do: :overflow

  def total(lines, target, quotes), do: lines |> Enum.map(&line(&1, target, quotes)) |> sum()

  @spec sum([integer() | :incomplete]) :: integer() | :incomplete | :empty
  def sum([]), do: :empty

  def sum(lines) do
    if :incomplete in lines do
      :incomplete
    else
      case bounded(Enum.sum(lines)) do
        :overflow -> :incomplete
        n -> n
      end
    end
  end
end
