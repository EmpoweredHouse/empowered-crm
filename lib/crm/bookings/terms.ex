defmodule Crm.Bookings.Terms do
  @moduledoc "Closed order format and exact annualization in source millionths."
  @max 9_223_372_036_854_775_807
  @spec id?(term()) :: boolean()
  def id?(s), do: is_binary(s) and Regex.match?(~r/\A[a-z0-9-]{1,64}\z/, s)

  @spec parse(binary()) :: {:ok, list()} | :invalid
  def parse(raw) when byte_size(raw) <= 65536 do
    with {%{"format" => 1, "lines" => lines} = m, nil, ""}
         when map_size(m) == 2 and length(lines) in 1..100 <-
           JSON.decode(raw, nil,
             object_finish: &unique/2,
             float: fn _ -> throw(:invalid) end,
             integer: &integer/1
           ),
         true <- Enum.all?(lines, &valid?/1),
         true <- Enum.uniq_by(lines, & &1["line_id"]) == lines do
      {:ok, lines}
    else
      _ -> :invalid
    end
  rescue
    ArgumentError -> :invalid
  catch
    :invalid -> :invalid
  end

  def parse(_), do: :invalid
  defp integer(s) when byte_size(s) <= 19, do: String.to_integer(s)
  defp integer(_), do: throw(:invalid)

  defp unique(pairs, acc) do
    m = Map.new(pairs)
    if map_size(m) != length(pairs), do: throw(:invalid)
    {m, acc}
  end

  defp valid?(
         %{
           "line_id" => id,
           "kind" => k,
           "starts_on" => date,
           "basis" => b,
           "amount_micros" => n,
           "currency_code" => code,
           "term" => t
         } = l
       ) do
    id?(id) and n in 0..@max and code in Crm.Reporting.Setting.codes() and is_binary(date) and
      byte_size(date) == 10 and
      match?({:ok, _}, Date.from_iso8601(date)) and
      ((k == "fixed_project" and b == "monthly" and t == "fixed") or k == "ta_position") and
      ((t == "fixed" and l["months"] in 0..1200) or
         (t == "indefinite" and not Map.has_key?(l, "months"))) and
      ((b == "daily" and l["benchmark_revision"] in 0..@max) or
         (b == "monthly" and not Map.has_key?(l, "benchmark_revision"))) and
      map_size(l) == 7 + if(t == "fixed", do: 1, else: 0) + if(b == "daily", do: 1, else: 0)
  end

  defp valid?(_), do: false

  @spec amount(map(), map()) :: integer() | :incomplete
  def amount(l, pins) do
    months = min(Map.get(l, "months", 12), 12)
    factor = if l["basis"] == "daily", do: pins[String.slice(l["starts_on"], 0, 4)], else: 12

    with days when is_integer(days) <- factor,
         n = l["amount_micros"] * months * days,
         true <- rem(n, 12) == 0 and div(n, 12) <= @max do
      div(n, 12)
    else
      _ -> :incomplete
    end
  end
end
