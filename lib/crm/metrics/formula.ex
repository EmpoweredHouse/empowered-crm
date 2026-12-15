defmodule Crm.Metrics.Formula do
  @moduledoc """
  Internal v1 formula boundary. Supply the immutable calculation and freshly
  authorized evidence for the same record on each call. Never cache the answer.
  """
  alias Crm.Metrics.Formula.{Quantity, Snapshot}
  @max_nodes 128
  @max_steps 256
  @type refusal :: :unavailable | :invalid
  @type answer ::
          {:ok, binary(), integer() | binary() | boolean()}
          | :unknown
          | :calculation_error
          | refusal()

  @spec validate(map(), map(), EhosContract.Actor.t()) :: :ok | refusal()
  def validate(pinned, current, actor) do
    with {:ok, _} <- prepare(pinned, current, actor), do: :ok
  end

  @spec evaluate(map(), map(), EhosContract.Actor.t()) :: answer()
  def evaluate(pinned, current, actor) do
    with {:ok, tree} <- prepare(pinned, current, actor) do
      Quantity.finish(pinned.unit, run(tree))
    end
  end

  @doc "Evaluate one typed synthetic case without a live record or active policy."
  @spec synthetic(binary(), binary(), map()) :: answer()
  def synthetic(expression, unit, inputs) do
    with {:ok, tree} <- compile_expression(%{expression: expression, unit: unit, inputs: inputs}) do
      Quantity.finish(unit, run(tree))
    end
  end

  @doc "Explain only the operations executed by the bounded v1 interpreter."
  @spec explain(map(), map(), struct(), boolean()) :: tuple() | atom()
  def explain(pinned, current, actor, replay?) do
    permitted =
      if replay?,
        do: Snapshot.historical?(pinned, current, actor),
        else: Snapshot.authorized?(pinned, current, actor)

    with true <- permitted, {:ok, tree} <- compile_expression(pinned) do
      {value, steps} = trace(tree, Jason.decode!(pinned.expression)["root"], [])
      {Quantity.finish(pinned.unit, value), Enum.reverse(steps)}
    end
  end

  defp trace({:if, test, a, b}, %{"args" => [condition, yes, no]}, acc) do
    {choice, steps} = trace(test, condition, acc)
    select_branch(choice, a, b, yes, no, [%{op: "if", condition: choice} | steps])
  end

  defp trace({op, x, y}, %{"args" => [left, right]}, acc) do
    {a, first} = trace(x, left, acc)
    {b, second} = trace(y, right, first)
    result = Quantity.calculate(op, a, b)
    {result, [%{op: op, left: exact(a), right: exact(b), result: exact(result)} | second]}
  end

  defp trace(value, %{"ref" => ref}, acc), do: {value, [%{ref: ref} | acc]}
  defp trace(value, node, acc), do: {value, [Map.take(node, ["unit", "value"]) | acc]}
  defp select_branch(true, a, _, yes, _, steps), do: trace(a, yes, steps)
  defp select_branch(false, _, b, _, no, steps), do: trace(b, no, steps)
  defp select_branch(other, _, _, _, _, steps), do: {other, steps}
  defp exact({n, d}), do: %{numerator: to_string(n), denominator: to_string(d)}
  defp exact(other), do: other

  defp prepare(pinned, current, actor) do
    if Snapshot.authorized?(pinned, current, actor) do
      compile_expression(pinned)
    else
      :unavailable
    end
  end

  @doc "Bounded reference discovery for yearly synthetic inputs. Full compilation still checks every case."
  def references(json) when byte_size(json) <= 16_384 do
    with {:ok, %{"root" => root}} <- Jason.decode(json),
         {_, refs, _} <- walk(root, 1, {@max_nodes, MapSet.new(), []}) do
      refs
    else
      _ -> throw(:invalid)
    end
  end

  def references(_), do: throw(:invalid)

  defp compile_expression(%{expression: json, inputs: inputs, unit: unit})
       when byte_size(json) <= 16_384 do
    options = [object_finish: &unique/2, integer: &reject_number/1, float: &reject_number/1]

    with {%{"format" => "v1", "root" => root} = envelope, nil, ""} when map_size(envelope) == 2 <-
           JSON.decode(json, nil, options),
         {_, refs, units} <- walk(root, 1, {@max_nodes, MapSet.new(), []}),
         :ok <- resolved(refs, inputs),
         true <- one_currency?(units, inputs),
         {type, tree} when type != :invalid <- build(root, inputs),
         true <- type == Quantity.unit(unit) do
      {:ok, tree}
    else
      :unavailable -> :unavailable
      _ -> :invalid
    end
  catch
    :invalid -> :invalid
  end

  defp compile_expression(_), do: :invalid

  defp unique(pairs, acc) do
    object = Map.new(pairs)
    if map_size(object) != length(pairs), do: throw(:invalid)
    {object, acc}
  end

  defp reject_number(_), do: throw(:invalid)

  # During structural inspection reserve one type-check and one execution
  # step per node. There are no calls, loops or jumps back into the tree.
  defp walk(_, depth, {remaining, _, _})
       when depth > 16 or remaining == 0 or (@max_nodes - remaining + 1) * 2 > @max_steps,
       do: throw(:invalid)

  defp walk(%{"ref" => id} = node, _, {remaining, refs, units})
       when map_size(node) == 1 and is_binary(id) and byte_size(id) in 1..128 do
    {remaining - 1, MapSet.put(refs, id), units}
  end

  defp walk(%{"unit" => name, "value" => _} = node, _, {remaining, refs, units})
       when map_size(node) == 2,
       do: {remaining - 1, refs, [name | units]}

  defp walk(%{"op" => _, "args" => args} = node, depth, {remaining, refs, units})
       when map_size(node) == 2 and is_list(args) do
    Enum.reduce(args, {remaining - 1, refs, units}, &walk(&1, depth + 1, &2))
  end

  defp walk(_, _, _), do: throw(:invalid)

  defp resolved(refs, inputs) do
    ids = MapSet.new(Map.keys(inputs))

    cond do
      MapSet.size(refs) > 32 -> :invalid
      not MapSet.subset?(refs, ids) -> :unavailable
      refs != ids -> :invalid
      true -> :ok
    end
  end

  # Even two dimensionless subexpressions may conceal different currencies.
  defp one_currency?(units, inputs) do
    names = Enum.map(inputs, fn {_, source} -> source.unit end) ++ units

    currencies =
      for name <- names,
          {code, _} <- [Quantity.unit(name)],
          code != nil,
          into: MapSet.new(),
          do: code

    MapSet.size(currencies) <= 1
  end

  defp build(%{"ref" => id}, inputs) do
    %{unit: name, value: value} = Map.fetch!(inputs, id)
    type = Quantity.unit(name)
    if value in [:cleared, :never], do: {type, :unknown}, else: literal(type, value)
  end

  defp build(%{"unit" => name, "value" => value}, _), do: literal(Quantity.unit(name), value)

  defp build(%{"op" => "if", "args" => [condition, yes, no]}, inputs) do
    {{nil, :boolean}, test} = require_boolean(build(condition, inputs))
    {type, a} = build(yes, inputs)
    {other, b} = build(no, inputs)
    if type != other, do: throw(:invalid)
    {type, {:if, test, a, b}}
  end

  defp build(%{"op" => op, "args" => [left, right]}, inputs) do
    {a, x} = build(left, inputs)
    {b, y} = build(right, inputs)
    type = Quantity.combine(op, a, b)
    if type == :invalid, do: throw(:invalid)
    {type, {op, x, y}}
  end

  defp build(_, _), do: throw(:invalid)

  defp require_boolean({{nil, :boolean}, _} = node), do: node
  defp require_boolean(_), do: throw(:invalid)

  defp literal(type, value) do
    case Quantity.parse(type, value) do
      :invalid -> throw(:invalid)
      exact -> {type, exact}
    end
  end

  defp run({:if, test, yes, no}) do
    case run(test) do
      true -> run(yes)
      false -> run(no)
      outcome -> outcome
    end
  end

  defp run({op, x, y}), do: Quantity.calculate(op, run(x), run(y))
  defp run(value), do: value
end
