defmodule Crm.CustomFields.Rules do
  @moduledoc "Closed constraint formats. A revision can widen a range or add options."
  @kinds [:company, :person, :opportunity]
  @types [:text, :number, :money, :boolean, :date, :single_choice]
  def kind(value), do: Enum.find(@kinds, &(Atom.to_string(&1) == value))
  def type(value), do: Enum.find(@types, &(Atom.to_string(&1) == value))
  def id?(id), do: is_binary(id) and byte_size(id) == 36 and Ecto.UUID.cast(id) == {:ok, id}
  def key?(key), do: is_binary(key) and Regex.match?(~r/\A[a-z][a-z0-9_]{0,62}\z/, key)
  def label?(s), do: is_binary(s) and byte_size(s) <= 160 and normalize(s) != ""

  def normalize(s),
    do:
      s
      |> String.normalize(:nfkc)
      |> String.split()
      |> Enum.join(" ")
      |> String.to_charlist()
      |> :string.casefold()
      |> List.to_string()

  def valid?(type, json) when is_binary(json) and byte_size(json) <= 8192 do
    with {:ok, %Jason.OrderedObject{} = object} <-
           Jason.decode(json, objects: :ordered_objects, floats: :decimals),
         true <- unique?(object) do
      valid_object?(type, Jason.decode!(json, floats: :decimals))
    else
      _ -> false
    end
  end

  def valid?(_, _), do: false

  defp unique?(%Jason.OrderedObject{values: pairs}),
    do:
      map_size(Map.new(pairs)) == length(pairs) and Enum.all?(pairs, fn {_, v} -> unique?(v) end)

  defp unique?(list) when is_list(list), do: Enum.all?(list, &unique?/1)
  defp unique?(_), do: true

  defp valid_object?(:single_choice, %{"options" => [_, _ | _] = options} = data)
       when map_size(data) == 1 do
    Enum.all?(options, &option?/1) and distinct?(options, & &1["id"]) and
      distinct?(options, &normalize(&1["label"]))
  end

  defp valid_object?(:text, %{"max_length" => n} = data) when map_size(data) == 1,
    do: n in 1..100_000

  defp valid_object?(:money, %{"currency" => currency} = data),
    do:
      is_binary(currency) and Regex.match?(~r/\A[A-Z]{3}\z/, currency) and
        valid_object?(:number, Map.delete(data, "currency"))

  defp valid_object?(type, data) when type in [:number, :date] do
    Map.keys(data) -- ~w(min max) == [] and Enum.all?(Map.values(data), &bound?(type, &1)) and
      (is_nil(data["min"]) or is_nil(data["max"]) or ordered?(data["min"], data["max"]))
  end

  defp valid_object?(type, data), do: type in [:boolean, :text] and data == %{}
  defp bound?(:number, n), do: is_integer(n) or is_struct(n, Decimal)

  defp bound?(:date, s),
    do: is_binary(s) and byte_size(s) == 10 and match?({:ok, _}, Date.from_iso8601(s))

  defp option?(%{"id" => id, "label" => label} = m),
    do: map_size(m) == 2 and (key?(id) or id?(id)) and label?(label)

  defp option?(_), do: false
  defp ordered?(a, b) when is_binary(a) and is_binary(b), do: a <= b
  defp ordered?(a, b), do: Decimal.compare(a, b) != :gt
  defp distinct?(items, fun), do: Enum.uniq_by(items, fun) == items

  def compatible?(type, old, new),
    do:
      compatible_data?(
        type,
        Jason.decode!(old, floats: :decimals),
        Jason.decode!(new, floats: :decimals)
      )

  defp compatible_data?(:single_choice, a, b),
    do: Enum.all?(a["options"], fn opt -> Enum.any?(b["options"], &(&1["id"] == opt["id"])) end)

  defp compatible_data?(_, a, b),
    do:
      a["currency"] == b["currency"] and
        Enum.all?(~w(min max max_length), fn k ->
          is_nil(b[k]) or
            (not is_nil(a[k]) and
               if(k == "min", do: ordered?(b[k], a[k]), else: ordered?(a[k], b[k])))
        end)
end
