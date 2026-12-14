defmodule Crm.Metrics.Proposal do
  @moduledoc "Translates a small, untrusted postfix expression into a local EUR formula."
  alias Crm.Metrics.{Formula, Package}

  @aliases %{"a" => "rate", "b" => "months", "c" => "indefinite"}
  @questions [
    "Should the term be capped?",
    "How should missing months be handled?",
    "Is the rate monthly?"
  ]
  @goals ["Total monthly charges", "Calculate monthly revenue", "Find the value of monthly fees"]
  @annual ["for a full year", "over twelve months"]
  @capped ["for at most one year of the contract", "for the contract capped at twelve months"]
  @full ["for the full contract", "over the agreed number of months"]

  @spec goals() :: [binary()]
  def goals, do: @goals

  @spec periods(binary()) :: [binary()]
  def periods("arr"), do: @annual
  def periods("abv"), do: Enum.map(@capped, &(&1 <> " and count indefinite terms as a year"))
  def periods(_), do: @full ++ @annual ++ @capped

  @spec annual?(binary()) :: boolean()
  def annual?(period), do: period in @annual

  @spec valid_prompt?(map()) :: boolean()
  def valid_prompt?(%{"description" => description, "aliases" => aliases}) when is_map(aliases) do
    units = %{"a" => "EUR/month", "b" => "month", "c" => "boolean"}

    Map.take(units, Map.keys(aliases)) == aliases and
      Enum.any?(@goals, fn goal ->
        Enum.any?(periods("custom") ++ periods("abv"), &(goal <> " " <> &1 == description))
      end)
  end

  def valid_prompt?(_), do: false

  @spec schema() :: map()
  def schema do
    token = %{
      anyOf: [
        object(%{ref: enum(Map.keys(@aliases))}),
        object(%{unit: enum(["EUR/month", "month"]), value: %{type: "string"}}),
        object(%{op: enum(~w(* min max if))})
      ]
    }

    number = %{type: ["string", "null"]}

    object(%{
      expression: %{type: "array", items: token},
      a: number,
      b: number,
      questions: %{type: "array", items: enum(@questions)}
    })
  end

  defp object(fields),
    do: %{
      type: "object",
      properties: fields,
      required: Map.keys(fields),
      additionalProperties: false
    }

  defp enum(values), do: %{type: "string", enum: values}

  @spec prompt(binary(), map()) :: map()
  def prompt(description, bindings) do
    %{
      description: description,
      aliases: for({id, name} <- @aliases, b = bindings[name], into: %{}, do: {id, b["unit"]}),
      instruction: """
      Design a EUR expression in postfix order using 3 to 9 tokens. Use every supplied alias and no other references.
      Binary operators consume left then right. The if operator consumes condition, true branch and false branch.
      A boolean alias means indefinite term. Use typed synthetic constants for absent inputs.
      Give one finite example with false for indefinite. Set a and b to synthetic digit strings for supplied aliases, otherwise null.
      Constants and examples use positive whole EUR per month up to 1000000000 or whole months up to 120.
      Ask one question from the list.
      """
    }
  end

  @spec decode(binary()) :: term()
  def decode(bytes) do
    {data, nil, ""} =
      JSON.decode(bytes, nil,
        object_finish: fn pairs, acc ->
          m = Map.new(pairs)
          if map_size(m) != length(pairs), do: throw(:invalid)
          {m, acc}
        end
      )

    data
  rescue
    _ -> nil
  catch
    :invalid -> nil
  end

  @spec build(binary(), map()) :: {:ok, binary(), binary()} | :invalid
  def build(bytes, %{bindings: bindings, key: key}) when byte_size(bytes) <= 4096 do
    with %{"expression" => tokens, "a" => a, "b" => b, "questions" => [q]} = reply
         when map_size(reply) == 4 and q in @questions and is_list(tokens) and
                length(tokens) in 3..9 <- decode(bytes),
         [%{op: _} = root] <- Enum.reduce(tokens, [], &push/2),
         expr = Jason.encode!(%{format: "v1", root: root}),
         true <- Formula.references(expr) == MapSet.new(Map.keys(bindings)),
         inputs = example(bindings, a, b),
         {:ok, _, _} <-
           Formula.synthetic(
             expr,
             "EUR",
             Map.new(bindings, fn {name, binding} ->
               {name, %{unit: binding["unit"], value: inputs[name]}}
             end)
           ) do
      sample = %{"inputs" => inputs, "date" => "2026-12-01", "expected" => "unknown"}
      cases = if key in ~w(abv arr), do: Jason.decode!(Package.template(key))["cases"], else: []

      package = %{
        format: "v1",
        evaluator: 1,
        expression_version: 1,
        unit: "EUR",
        expression: expr,
        bindings: bindings,
        parameters: %{},
        cases: [sample | cases]
      }

      {:ok, Jason.encode!(package), q}
    else
      _ -> :invalid
    end
  catch
    :invalid -> :invalid
  end

  def build(_, _), do: :invalid

  defp push(%{"ref" => id} = t, stack) when map_size(t) == 1 and is_map_key(@aliases, id),
    do: [%{ref: @aliases[id]} | stack]

  defp push(%{"unit" => u, "value" => v} = t, stack)
       when map_size(t) == 2 and u in ["EUR/month", "month"],
       do: [%{unit: u, value: amount(u, v)} | stack]

  defp push(%{"op" => op} = t, [right, left | rest])
       when map_size(t) == 1 and op in ~w(* min max),
       do: [%{op: op, args: [left, right]} | rest]

  defp push(%{"op" => "if"} = t, [no, yes, condition | rest]) when map_size(t) == 1,
    do: [%{op: "if", args: [condition, yes, no]} | rest]

  defp push(_, _), do: throw(:invalid)

  defp example(bindings, a, b) do
    if (!bindings["rate"] and a != nil) or (!bindings["months"] and b != nil), do: throw(:invalid)

    Map.new(bindings, fn
      {"rate", _} -> {"rate", amount("EUR/month", a)}
      {"months", _} -> {"months", amount("month", b)}
      {"indefinite", _} -> {"indefinite", false}
    end)
  end

  defp amount(unit, v) do
    unless is_binary(v) and Regex.match?(~r/\A[1-9][0-9]{0,9}\z/, v), do: throw(:invalid)
    n = String.to_integer(v)

    cond do
      unit == "EUR/month" and n <= 1_000_000_000 -> v <> "000000"
      unit == "month" and n <= 120 -> v
      true -> throw(:invalid)
    end
  end
end
