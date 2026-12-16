defmodule Crm.DirectoryPage do
  @moduledoc """
  Bounds and SQL predicates for a page of directory rows. The caller supplies
  trusted field types and SQL expressions for this request. A money field
  supplies an {amount_micros, currency_code} pair of expressions.
  """

  import Ecto.Query
  alias Crm.DirectoryFilters

  @type expression :: Ecto.Query.DynamicExpr.t()
  @type fields :: %{String.t() => expression() | {expression(), expression()}}

  @spec prepare(map(), :person | :company, DirectoryFilters.catalogue()) ::
          {:ok, map()} | :invalid
  def prepare(params, kind, catalogue) do
    with page when page in 1..1000 <- params.page || 1,
         size when size in 1..100 <- params.page_size || 25,
         true <- valid_search?(params.q),
         {:ok, tree} <- decode(params.filter, kind, catalogue) do
      {:ok,
       %{
         limit: size,
         offset: (page - 1) * size,
         tree: tree,
         direction: if(params.dir == :desc, do: :desc_nulls_last, else: :asc_nulls_last)
       }}
    else
      _ -> :invalid
    end
  end

  defp valid_search?(nil), do: true

  defp valid_search?(q),
    do:
      byte_size(q) <= 128 and String.valid?(q) and
        String.trim(q) != "" and not String.contains?(q, <<0>>)

  defp decode(nil, _, _), do: {:ok, nil}

  defp decode(json, kind, catalogue) when byte_size(json) <= 4096 do
    with {:ok, object} <- Jason.decode(json, objects: :ordered_objects) do
      DirectoryFilters.validate(kind, unique_keys(object), catalogue)
    end
  end

  defp decode(_, _, _), do: :invalid

  # A repeated key could silently remove a whole branch during decoding.
  defp unique_keys(%Jason.OrderedObject{values: pairs}) do
    object = Map.new(pairs, fn {key, value} -> {key, unique_keys(value)} end)
    if map_size(object) == length(pairs), do: object, else: :invalid
  end

  defp unique_keys(list) when is_list(list), do: Enum.map(list, &unique_keys/1)
  defp unique_keys(value), do: value

  @spec uses?(DirectoryFilters.tree() | nil, String.t()) :: boolean()
  def uses?(nil, _), do: false
  def uses?({:leaf, key, _, _, _}, field), do: key == field
  def uses?({_, children}, field), do: Enum.any?(children, &uses?(&1, field))

  @spec predicate(DirectoryFilters.tree() | nil, fields()) :: expression()
  def predicate(nil, _), do: dynamic(true)

  def predicate({:and, children}, fields) do
    Enum.reduce(children, dynamic(true), fn child, acc ->
      dynamic(^acc and ^predicate(child, fields))
    end)
  end

  def predicate({:or, children}, fields) do
    Enum.reduce(children, dynamic(false), fn child, acc ->
      dynamic(^acc or ^predicate(child, fields))
    end)
  end

  def predicate({:leaf, key, :money, op, value}, fields) do
    {amount, code} = Map.fetch!(fields, key)
    money(amount, code, op, value)
  end

  def predicate({:leaf, key, _, op, value}, fields),
    do: compare(Map.fetch!(fields, key), op, value)

  defp money(amount, code, "unknown", _), do: dynamic(is_nil(^amount) and is_nil(^code))

  defp money(amount, code, op, value) do
    dynamic(
      ^amount >= 0 and ^code == ^value["currency_code"] and
        ^compare(amount, op, value["amount_micros"])
    )
  end

  defp compare(field, "unknown", _), do: dynamic(is_nil(^field))
  defp compare(field, "in", ids), do: dynamic(^field in ^ids)
  defp compare(field, "eq", value), do: dynamic(^field == ^value)
  defp compare(field, "lt", value), do: dynamic(^field < ^value)
  defp compare(field, "lte", value), do: dynamic(^field <= ^value)
  defp compare(field, "gt", value), do: dynamic(^field > ^value)
  defp compare(field, "gte", value), do: dynamic(^field >= ^value)

  defp compare(field, "contains", value) do
    dynamic(
      fragment(
        ~s|strpos(lower(? COLLATE "und-x-icu") COLLATE "C", lower(?::text COLLATE "und-x-icu") COLLATE "C") > 0|,
        ^field,
        ^value
      )
    )
  end

  @spec search([expression()], String.t() | nil) :: expression()
  def search(_, nil), do: dynamic(true)

  def search(fields, q) do
    Enum.reduce(fields, dynamic(false), fn field, acc ->
      dynamic(^acc or ^compare(field, "contains", q))
    end)
  end

  @spec normalized(expression()) :: expression()
  def normalized(field),
    do: dynamic(fragment(~s|lower(nullif(btrim(?), '') COLLATE "und-x-icu") COLLATE "C"|, ^field))
end
