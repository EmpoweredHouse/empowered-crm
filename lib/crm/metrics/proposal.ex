defmodule Crm.Metrics.Proposal do
  @moduledoc "Closed monthly money grammar. The provider cannot supply identifiers, code, prose or package metadata."
  alias Crm.Metrics.Package

  @rules %{
    "months" => "Multiply monthly rate by contract months",
    "annual" => "Annualize the monthly rate",
    "capped" => "Cap contract months at a year and use a year for indefinite terms"
  }
  @questions [
    "Should the term be capped?",
    "How should missing months be handled?",
    "Is the rate monthly?"
  ]

  @spec rules(binary()) :: map()
  def rules("abv"), do: Map.take(@rules, ["capped"])
  def rules("arr"), do: Map.take(@rules, ["annual"])
  def rules(_), do: Map.take(@rules, ["months", "annual"])

  @spec schema() :: map()
  def schema do
    fields = %{
      operation: enum(["multiply"]),
      term: enum(Map.keys(@rules)),
      rate: %{type: "string"},
      months: %{type: "string"},
      expected: %{type: "string"},
      questions: %{type: "array", items: enum(@questions)}
    }

    %{type: "object", properties: fields, required: Map.keys(fields), additionalProperties: false}
  end

  defp enum(values), do: %{type: "string", enum: values}

  @spec prompt(binary(), map()) :: map()
  def prompt(term, bindings) do
    %{
      description: Map.fetch!(@rules, term),
      term: term,
      aliases: Map.new(bindings, fn {name, b} -> {name, b["unit"]} end),
      instruction:
        "Propose a multiplication and one synthetic positive finite case. Supply whole EUR monthly rate, months and expected whole EUR total as digit strings. Annual means twelve months. Use a fixed synthetic constant for each missing alias. Ask one review question."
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
  def build(bytes, %{term: term, bindings: bindings, key: key}) when byte_size(bytes) <= 4096 do
    with %{
           "operation" => "multiply",
           "term" => ^term,
           "rate" => r,
           "months" => m,
           "expected" => e,
           "questions" => [q]
         } = reply
         when map_size(reply) == 6 and q in @questions <- decode(bytes),
         true <-
           Enum.all?([r, m, e], &(is_binary(&1) and Regex.match?(~r/\A[1-9][0-9]{0,9}\z/, &1))),
         true <- String.to_integer(m) <= 120 and (term != "annual" or m == "12") do
      p = Package.template(key) |> Jason.decode!()
      rate = r <> "000000"
      values = %{"rate" => rate, "months" => m, "indefinite" => false}

      sample = %{
        "inputs" => Map.take(values, Map.keys(bindings)),
        "date" => "2026-12-01",
        "expected" => e <> "000000"
      }

      cases = if key in ~w(abv arr), do: Enum.uniq([sample | p["cases"]]), else: [sample]
      expression = if term == "capped", do: p["expression"], else: expression(bindings, rate, m)

      {:ok,
       Jason.encode!(%{p | "bindings" => bindings, "cases" => cases, "expression" => expression}),
       q}
    else
      _ -> :invalid
    end
  end

  def build(_, _), do: :invalid

  defp expression(bindings, rate, months) do
    args =
      for {name, unit, value} <- [{"rate", "EUR/month", rate}, {"months", "month", months}] do
        if Map.has_key?(bindings, name), do: %{ref: name}, else: %{unit: unit, value: value}
      end

    Jason.encode!(%{format: "v1", root: %{op: "*", args: args}})
  end
end
