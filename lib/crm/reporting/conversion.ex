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
  def line(%{amount_micros: n, currency_code: source}, target, quotes)
      when is_integer(n) and n in (-@max - 1)..@max//1 do
    cond do
      target not in Crm.Reporting.Setting.codes() or source not in Crm.Reporting.Setting.codes() ->
        :incomplete

      source == target ->
        n

      quotes[source] && quotes[target] ->
        rounded(n * quotes[target], quotes[source])

      true ->
        :incomplete
    end
  end

  def line(_, _, _), do: :incomplete

  defp rounded(n, d) do
    q = div(abs(n), d)
    r = 2 * rem(abs(n), d)
    magnitude = if r > d or (r == d and rem(q, 2) == 1), do: q + 1, else: q
    bounded(if n < 0, do: -magnitude, else: magnitude)
  end

  defp bounded(n) when n in (-@max - 1)..@max//1, do: n
  defp bounded(_), do: :incomplete
  def total([], _, _), do: :empty

  def total(lines, target, quotes) do
    Enum.reduce_while(lines, 0, fn value, sum ->
      case line(value, target, quotes) do
        :incomplete -> {:halt, :incomplete}
        n -> {:cont, sum + n}
      end
    end)
    |> finish()
  end

  defp finish(:incomplete), do: :incomplete
  defp finish(sum), do: bounded(sum)
end
