defmodule Crm.Metrics.Formula.Quantity do
  @moduledoc "Typed arithmetic on reduced integer fractions. Money stays in micros throughout."
  @dimensions %{
    "ratio" => {0, 0, 0},
    "day" => {0, 1, 0},
    "month" => {0, 0, 1},
    "day/month" => {0, 1, -1}
  }
  @money %{"money" => {1, 0, 0}, "money/day" => {1, -1, 0}, "money/month" => {1, 0, -1}}
  @limit Integer.pow(10, 38) - 1
  @max_micros 9_223_372_036_854_775_807

  @spec unit(term()) :: tuple() | :invalid
  def unit("boolean"), do: {nil, :boolean}

  def unit(name) when is_binary(name) and byte_size(name) <= 10 do
    case name do
      <<currency::binary-size(3), suffix::binary>> ->
        if Crm.Values.CurrencyCode.iso_4217(currency),
          do: dimension(currency, @money["money" <> suffix]),
          else: dimension(nil, @dimensions[name])

      _ ->
        dimension(nil, @dimensions[name])
    end
  end

  def unit(_), do: :invalid
  defp dimension(_, nil), do: :invalid
  defp dimension(currency, dimension), do: {currency, dimension}

  @spec combine(binary(), tuple(), tuple()) :: tuple() | :invalid
  def combine(_, {_, :boolean}, _), do: :invalid
  def combine(_, _, {_, :boolean}), do: :invalid
  def combine(op, u, u) when op in ~w(+ - min max), do: u
  def combine(op, u, u) when op in ~w(< <= == != > >=), do: unit("boolean")

  def combine(op, {a, {m, d, t}}, {b, {n, e, s}}) when op in ["*", "/"] do
    sign = if op == "*", do: 1, else: -1
    dims = {m + sign * n, d + sign * e, t + sign * s}

    cond do
      a != nil and b != nil and a != b -> :invalid
      dims in Map.values(@dimensions) -> {nil, dims}
      dims in Map.values(@money) -> {a || b, dims}
      true -> :invalid
    end
  end

  def combine(_, _, _), do: :invalid

  @spec parse(term(), term()) :: term()
  def parse({nil, :boolean}, b) when is_boolean(b), do: b
  def parse({nil, :boolean}, _), do: :invalid

  def parse({currency, _}, text) when is_binary(text) and byte_size(text) <= 40 do
    if Regex.match?(~r/\A-?(0|[1-9][0-9]{0,37})(\.[0-9]{1,12})?\z/, text) do
      decimal(currency, String.split(text, "."))
    else
      :invalid
    end
  end

  def parse(_, _), do: :invalid

  defp decimal(nil, [whole, fraction]) do
    if byte_size(String.trim_leading(whole, "-")) + byte_size(fraction) <= 38,
      do: reduce(String.to_integer(whole <> fraction), Integer.pow(10, byte_size(fraction))),
      else: :invalid
  end

  defp decimal(nil, [whole]), do: {String.to_integer(whole), 1}

  defp decimal(_, [whole]) do
    n = String.to_integer(whole)
    if n in (-@max_micros - 1)..@max_micros, do: {n, 1}, else: :invalid
  end

  defp decimal(_, _), do: :invalid

  @spec calculate(binary(), term(), term()) :: term()
  def calculate(_, :calculation_error, _), do: :calculation_error
  def calculate(_, _, :calculation_error), do: :calculation_error
  def calculate("/", _, {0, _}), do: :calculation_error
  def calculate(_, :unknown, _), do: :unknown
  def calculate(_, _, :unknown), do: :unknown

  def calculate(op, {a, b} = x, {c, d} = y) do
    case op do
      "+" -> reduce(a * d + c * b, b * d)
      "-" -> reduce(a * d - c * b, b * d)
      "*" -> reduce(a * c, b * d)
      "/" -> reduce(a * d, b * c)
      "min" -> if a * d <= c * b, do: x, else: y
      "max" -> if a * d >= c * b, do: x, else: y
      "<" -> a * d < c * b
      "<=" -> a * d <= c * b
      "==" -> a * d == c * b
      "!=" -> a * d != c * b
      ">" -> a * d > c * b
      ">=" -> a * d >= c * b
    end
  end

  # Inputs have at most 38 digits each, so even the sum of two cross-products
  # has at most 77 digits. Reduce before admitting a pair to the next operation.
  defp reduce(a, b) do
    divisor = Integer.gcd(a, b) * if(b < 0, do: -1, else: 1)
    n = div(a, divisor)
    d = div(b, divisor)
    if abs(n) <= @limit and d <= @limit, do: {n, d}, else: :calculation_error
  end

  @spec finish(binary(), term()) :: term()
  def finish(_, outcome) when outcome in [:unknown, :calculation_error], do: outcome
  def finish("boolean", b), do: {:ok, "boolean", b}

  def finish(name, {n, d}) do
    cond do
      name in Map.keys(@dimensions) -> decimal_result(name, n, d)
      d == 1 and n in (-@max_micros - 1)..@max_micros -> {:ok, name, n}
      true -> :calculation_error
    end
  end

  defp decimal_result(name, n, d) do
    scale = Integer.pow(10, 12)

    if rem(scale, d) == 0 do
      sign = if n < 0, do: "-", else: ""
      whole = Integer.to_string(div(abs(n), d))

      fraction =
        (rem(abs(n), d) * div(scale, d))
        |> Integer.to_string()
        |> String.pad_leading(12, "0")
        |> String.trim_trailing("0")

      suffix = if fraction == "", do: "", else: "." <> fraction
      {:ok, name, sign <> whole <> suffix}
    else
      :calculation_error
    end
  end

  def money?(unit), do: match?({code, _} when is_binary(code), unit(unit))
  def editable(_, nil), do: ""
  def editable(_, v) when v in ["unknown", "error"], do: v

  def editable(unit, v) do
    if money?(unit) do
      n = String.to_integer(v)

      fraction =
        rem(abs(n), 1_000_000)
        |> to_string()
        |> String.pad_leading(6, "0")
        |> String.trim_trailing("0")

      suffix = if fraction == "", do: "", else: "." <> String.pad_trailing(fraction, 2, "0")
      if(n < 0, do: "-", else: "") <> to_string(div(abs(n), 1_000_000)) <> suffix
    else
      to_string(v)
    end
  end

  def display(_, v) when v in ["unknown", "error"], do: String.capitalize(v)

  def display(unit, v) do
    [whole | tail] = String.split(editable(unit, v), ".")
    number = String.replace(whole, ~r/\B(?=(\d{3})+(?!\d))/, ",")
    unit <> " " <> Enum.join([number | tail], ".")
  end
end
