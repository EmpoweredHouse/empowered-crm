defmodule Crm.DirectoryFilters do
  @moduledoc """
  Validates directory filters for both SQL queries and string-keyed fixtures.

  The caller supplies only active fields readable by this viewer, indexed by
  record kind and stable field ID. Recompile when permissions or definitions
  change. A predicate must only receive authorized rows of the selected kind.
  """

  @max_depth 5
  @max_nodes 64
  @max_integer 9_223_372_036_854_775_807
  @invalid {:error, :invalid_filter}

  @type field_type ::
          :text
          | :identifier
          | :number
          | :boolean
          | :date
          | :money
          | :rating
          | :count
          | {:choice, [String.t()]}
  @type catalogue :: %{
          optional(:company | :person) => %{String.t() => field_type()},
          optional(:industry_nodes) => [struct()]
        }

  @doc "Validates the whole tree before any fixture can be evaluated."
  @spec compile(:company | :person, term(), catalogue()) ::
          {:ok, (map() -> boolean())} | {:error, :invalid_filter}
  def compile(kind, filter, catalogue) do
    with {:ok, tree} <- validate(kind, filter, catalogue) do
      {:ok, fn row -> evaluate(tree, row) end}
    end
  end

  @type tree :: {:and | :or, [tree()]} | {:leaf, String.t(), field_type(), String.t(), term()}

  @spec validate(:company | :person, term(), catalogue()) ::
          {:ok, tree()} | {:error, :invalid_filter}
  def validate(kind, filter, catalogue) when kind in [:company, :person] do
    with %{^kind => fields} when is_map(fields) <- catalogue,
         {:ok, tree, _remaining} <- parse(filter, fields, 1, @max_nodes) do
      {:ok, expand(tree, Map.get(catalogue, :industry_nodes))}
    else
      _ -> @invalid
    end
  end

  def validate(_, _, _), do: @invalid

  # Expand only after every branch has passed the structural and value checks.
  defp expand(tree, nil), do: tree
  defp expand({op, children}, nodes), do: {op, Enum.map(children, &expand(&1, nodes))}

  defp expand({:leaf, "industry_id", {:choice, _}, "eq", id}, nodes) do
    root = Enum.find(nodes, &(&1.industry_id == id))

    ids =
      for {node, _} <- Crm.Industries.Tree.subtree(nodes, root), uniq: true, do: node.industry_id

    {:leaf, "industry_id", :identifier, "in", ids}
  end

  defp expand(leaf, _), do: leaf

  defp parse(_, _, depth, budget) when depth > @max_depth or budget == 0, do: @invalid

  defp parse(%{"and" => [_ | _] = children} = node, fields, depth, budget)
       when map_size(node) == 1,
       do: group(children, fields, depth + 1, budget - 1, [], :and)

  defp parse(%{"or" => [_ | _] = children} = node, fields, depth, budget)
       when map_size(node) == 1,
       do: group(children, fields, depth + 1, budget - 1, [], :or)

  defp parse(%{"field" => key, "op" => op} = node, fields, _, budget)
       when is_binary(key) and byte_size(key) in 1..128 do
    type = Map.get(fields, key)

    if String.valid?(key) and op in operators(type) and valid_operand?(node, type) do
      {:ok, {:leaf, key, type, op, node["value"]}, budget - 1}
    else
      @invalid
    end
  end

  defp parse(_, _, _, _), do: @invalid

  defp group([child | rest], fields, depth, budget, acc, combine) do
    with {:ok, tree, left} <- parse(child, fields, depth, budget) do
      group(rest, fields, depth, left, [tree | acc], combine)
    end
  end

  defp group([], _, _, budget, acc, combine) do
    {:ok, {combine, Enum.reverse(acc)}, budget}
  end

  defp group(_, _, _, _, _, _), do: @invalid

  defp evaluate({:and, children}, row), do: Enum.all?(children, &evaluate(&1, row))
  defp evaluate({:or, children}, row), do: Enum.any?(children, &evaluate(&1, row))

  defp evaluate({:leaf, key, type, op, value}, row),
    do: matches?(Map.get(row, key), type, op, value)

  defp operators(:identifier), do: ~w(unknown eq)
  defp operators(:text), do: ~w(unknown eq contains)
  defp operators(:boolean), do: ~w(unknown eq)
  defp operators({:choice, ids}) when is_list(ids), do: ~w(unknown eq)

  defp operators(type) when type in [:number, :rating, :count, :date, :money],
    do: ~w(unknown eq lt lte gt gte)

  defp operators(_), do: []

  defp valid_operand?(%{"op" => "unknown"} = node, _), do: map_size(node) == 2

  defp valid_operand?(%{"value" => value} = node, type) when map_size(node) == 3,
    do:
      (type not in [:text, :identifier] or (is_binary(value) and byte_size(value) <= 256)) and
        valid?(type, value)

  defp valid_operand?(_, _), do: false

  defp valid?(type, value) when type in [:text, :identifier] and is_binary(value),
    do: String.valid?(value) and not String.contains?(value, <<0>>) and String.trim(value) != ""

  defp valid?(:boolean, value), do: is_boolean(value)
  defp valid?(:number, value), do: is_number(value) and abs(value) <= @max_integer
  defp valid?(:rating, value), do: value in 1..5
  defp valid?(:count, value), do: value in 0..@max_integer

  defp valid?({:choice, ids}, value) when is_binary(value) and byte_size(value) in 1..128,
    do: String.valid?(value) and value in ids

  defp valid?(:date, value) when is_binary(value) and byte_size(value) == 10,
    do: match?({:ok, _}, Date.from_iso8601(value))

  defp valid?(:money, %{"currency_code" => code, "amount_micros" => amount} = money)
       when map_size(money) == 2 and is_binary(code) and byte_size(code) == 3,
       do: valid?(:count, amount) and Crm.Values.CurrencyCode.iso_4217(code)

  defp valid?(_, _), do: false

  defp matches?(actual, _, "unknown", _), do: is_nil(actual)

  defp matches?(actual, type, op, expected),
    do: valid?(type, actual) and compare(actual, op, expected)

  defp compare(%{"currency_code" => code, "amount_micros" => amount}, op, expected),
    do: code == expected["currency_code"] and compare(amount, op, expected["amount_micros"])

  defp compare(actual, "contains", expected),
    do: String.contains?(String.downcase(actual), String.downcase(expected))

  defp compare(actual, "in", ids), do: actual in ids
  defp compare(actual, "eq", expected), do: actual == expected
  defp compare(actual, "lt", expected), do: actual < expected
  defp compare(actual, "lte", expected), do: actual <= expected
  defp compare(actual, "gt", expected), do: actual > expected
  defp compare(actual, "gte", expected), do: actual >= expected
end
