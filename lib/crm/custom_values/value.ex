defmodule Crm.CustomValues.Value do
  @moduledoc "Closed, exact JSON envelopes. Money bounds use currency units."
  @spec valid?(map() | nil, term()) :: boolean()
  def valid?(%{"field_type" => type, "constraints" => constraints}, json) when is_binary(json) do
    with {:ok, %Jason.OrderedObject{} = object} <-
           Jason.decode(json, objects: :ordered_objects, floats: :decimals),
         true <- unique?(object),
         %{"type" => ^type, "value" => v} = data when map_size(data) == 2 <-
           Jason.decode!(json, floats: :decimals),
         {:ok, bounds} <- Jason.decode(constraints, floats: :decimals) do
      valid(type, v, bounds)
    else
      _ -> false
    end
  end

  def valid?(_, _), do: false

  defp unique?(%Jason.OrderedObject{values: pairs}),
    do:
      map_size(Map.new(pairs)) == length(pairs) and Enum.all?(pairs, fn {_, v} -> unique?(v) end)

  defp unique?(v), do: not is_list(v)
  defp valid("boolean", v, _), do: is_boolean(v)

  defp valid("text", v, b) when is_binary(v),
    do: String.trim(v) != "" and String.length(v) <= Map.get(b, "max_length", 100_000)

  defp valid("number", v, b) when is_integer(v) or is_struct(v, Decimal), do: range(v, b)

  defp valid("money", %{"amount_micros" => n, "currency_code" => c} = m, %{"currency" => c} = b)
       when map_size(m) == 2 and is_integer(n),
       do: range(Decimal.new(if(n < 0, do: -1, else: 1), abs(n), -6), b)

  defp valid("single_choice", v, b), do: Enum.any?(b["options"], &(&1["id"] == v))

  defp valid("date", v, b) when is_binary(v) and byte_size(v) == 10 do
    match?({:ok, _}, Date.from_iso8601(v)) and (is_nil(b["min"]) or v >= b["min"]) and
      (is_nil(b["max"]) or v <= b["max"])
  end

  defp valid(_, _, _), do: false

  defp range(v, b),
    do:
      (is_nil(b["min"]) or Decimal.compare(v, b["min"]) != :lt) and
        (is_nil(b["max"]) or Decimal.compare(v, b["max"]) != :gt)
end
