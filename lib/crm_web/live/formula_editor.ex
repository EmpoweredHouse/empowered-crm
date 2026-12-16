defmodule CrmWeb.Live.FormulaEditor do
  @moduledoc "Server-owned rule tree, typed input choices and decimal example forms."
  alias Crm.Metrics.Formula.Quantity
  alias CrmWeb.ContractCall

  @operators ~w(+ - * / min max == != < <= > >= if)
  def operators, do: @operators

  def open(bytes, actor, kind) do
    p = Jason.decode!(bytes)
    root = Jason.decode!(p["expression"])["root"]
    sources = choices(actor, kind)
    nodes = flatten(root, "r", p, sources)
    cases = Enum.map(p["cases"], &example(&1, p))

    %{
      unit: p["unit"],
      version: to_string(p["expression_version"]),
      nodes: nodes,
      rows:
        for(
          {key, row} <- Enum.sort(p["parameters"]),
          do: Map.put(row, "key", key) |> Map.new(fn {k, v} -> {k, to_string(v)} end)
        ),
      cases: cases,
      trial: hd(cases),
      sources: sources,
      bindings: p["bindings"]
    }
  end

  defp choices(actor, kind) do
    if Crm.CustomValues.allowed?(actor, kind, :current) and
         Crm.CustomFields.permits?(actor, "list_custom_fields") do
      fields(actor, kind, "start")
      |> Enum.flat_map(fn f ->
        for u <- units(f),
            do: %{
              name: f.name,
              binding: %{"field_id" => f.field_id, "version" => f.version, "unit" => u}
            }
      end)
      |> Enum.with_index()
      |> Map.new(fn {choice, i} -> {"field_#{i}", choice} end)
    else
      %{}
    end
  end

  defp fields(actor, kind, cursor) do
    rows =
      ContractCall.rows(actor, "crm.list_custom_fields", %{
        record_kind: kind,
        status: :active,
        cursor: cursor,
        limit: 100
      })

    if length(rows) == 100, do: rows ++ fields(actor, kind, List.last(rows).field_id), else: rows
  end

  defp units(%{field_type: :number}), do: ~w(ratio month day day/month)
  defp units(%{field_type: :boolean}), do: ["boolean"]

  defp units(%{field_type: :money, constraints: c}) do
    currency = Jason.decode!(c)["currency"]
    [currency, currency <> "/month", currency <> "/day"]
  end

  defp units(_), do: []

  defp flatten(%{"op" => op, "args" => args}, path, p, sources) do
    Enum.with_index(args, 1)
    |> Enum.reduce(%{path => %{"choice" => op}}, fn {arg, i}, acc ->
      Map.merge(acc, flatten(arg, path <> to_string(i), p, sources))
    end)
  end

  defp flatten(%{"value" => v, "unit" => u}, path, _, _),
    do: %{path => %{"choice" => "constant", "unit" => u, "value" => decimal(u, v)}}

  defp flatten(%{"ref" => name}, path, p, sources) do
    binding = p["bindings"][name]

    choice =
      cond do
        !binding ->
          "annual:" <> (get_in(p, ["parameters", name, "source"]) || name)

        binding["synthetic"] ->
          "sample:" <> name

        true ->
          Enum.find_value(sources, "missing:" <> name, fn {k, v} ->
            if v.binding == binding, do: k
          end)
      end

    %{path => %{"choice" => choice, "ref" => name}}
  end

  defp example(c, p) do
    inputs =
      Map.new(c["inputs"], fn {key, v} -> {key, decimal(p["bindings"][key]["unit"], v)} end)

    %{"date" => c["date"], "expected" => decimal(p["unit"], c["expected"]), "inputs" => inputs}
  end

  defdelegate decimal(unit, value), to: Quantity, as: :editable
  defdelegate display(unit, value), to: Quantity

  @spec valid_amount?(binary(), binary()) :: boolean()
  def valid_amount?(unit, text) do
    Quantity.parse(Quantity.unit(unit), value(unit, text)) != :invalid
  catch
    :invalid -> false
  end

  defp value("boolean", "true"), do: true
  defp value("boolean", "false"), do: false

  defp value(u, v) do
    if Quantity.money?(u) do
      if !Regex.match?(~r/\A-?(?:\d{1,13}|\d{1,3}(?:,\d{3}){1,4})(?:\.\d{1,6})?\z/, v),
        do: throw(:invalid)

      [whole | fraction] = String.split(String.replace(v, ",", ""), ".")

      String.to_integer(whole <> String.pad_trailing(List.first(fraction, ""), 6, "0"))
      |> to_string()
    else
      v
    end
  end

  defp valid_form?(v, _) when is_binary(v), do: byte_size(v) <= 128

  defp valid_form?(map, depth) when is_map(map) and depth > 0,
    do: Enum.all?(map, fn {_, v} -> valid_form?(v, depth - 1) end)

  defp valid_form?(_, _), do: false

  def change(f, attrs) when is_map(attrs) do
    if !valid_form?(attrs, 4), do: throw(:invalid)

    rows =
      update_list(f.rows, attrs["rows"], fn row, a ->
        Map.merge(row, Map.take(a, ~w(year version value unit from through source)))
      end)

    nodes =
      f.nodes
      |> Enum.sort()
      |> Enum.reduce(f.nodes, fn {path, node}, acc ->
        if acc[path] == node do
          input = get_in(attrs, ["nodes", path]) || %{}
          change_node(acc, path, node, input, f, rows)
        else
          acc
        end
      end)

    updated = %{
      f
      | nodes: nodes,
        rows: rows,
        unit: attrs["unit"] || f.unit,
        version: attrs["version"] || f.version
    }

    keys = Map.keys(bindings(updated))
    cases = update_list(f.cases, attrs["cases"], &update_case(&1, &2, keys))
    result = %{updated | cases: cases, trial: update_case(f.trial, attrs["trial"] || %{}, keys)}
    if valid_fields?(result), do: result, else: throw(:invalid)
  end

  defp valid_fields?(f) do
    is_binary(f.unit) and is_binary(f.version) and
      Enum.all?(Map.values(f.nodes) ++ f.rows, &strings?/1) and
      Enum.all?([f.trial | f.cases], fn c ->
        strings?(Map.delete(c, "inputs")) and strings?(c["inputs"])
      end)
  end

  defp strings?(m), do: Enum.all?(Map.values(m), &is_binary/1)

  defp change_node(acc, path, node, input, f, rows) do
    choice = input["choice"] || node["choice"]

    if choice == node["choice"] do
      Map.put(acc, path, Map.merge(node, Map.take(input, ~w(unit value))))
    else
      replace_node(acc, path, choice, f, rows)
    end
  end

  defp update_list(list, attrs, fun) do
    Enum.with_index(list)
    |> Enum.map(fn {row, i} -> fun.(row, (attrs || %{})[to_string(i)] || %{}) end)
  end

  defp update_case(c, a, keys) do
    inputs = Map.merge(c["inputs"], a["inputs"] || %{})

    Map.merge(c, Map.take(a, ~w(date expected)))
    |> Map.put("inputs", Map.new(keys, &{&1, inputs[&1] || ""}))
  end

  defp replace_node(nodes, path, choice, f, rows) do
    remaining = Map.reject(nodes, fn {k, _} -> String.starts_with?(k, path) end)
    leaf = %{"choice" => "constant", "unit" => "ratio", "value" => "1"}

    cond do
      choice == "constant" ->
        Map.put(remaining, path, leaf)

      choice in @operators and byte_size(path) < 16 and map_size(remaining) < 125 ->
        Enum.reduce(
          1..if(choice == "if", do: 3, else: 2),
          Map.put(remaining, path, %{"choice" => choice}),
          fn i, a -> Map.put(a, path <> to_string(i), leaf) end
        )

      Map.has_key?(f.sources, choice) ->
        ref =
          Enum.find_value(remaining, choice, fn {_, n} ->
            if n["choice"] == choice, do: n["ref"]
          end)

        Map.put(remaining, path, %{"choice" => choice, "ref" => ref})

      Enum.any?(rows, &("annual:" <> &1["source"] == choice)) ->
        Map.put(remaining, path, %{
          "choice" => choice,
          "ref" => String.replace_prefix(choice, "annual:", "")
        })

      true ->
        throw(:invalid)
    end
  end

  def bindings(f) do
    for {_, %{"choice" => choice, "ref" => ref}} <- f.nodes,
        !String.starts_with?(choice, "annual:"),
        into: %{} do
      source = f.sources[choice]
      {ref, if(source, do: source.binding, else: f.bindings[ref])}
    end
  end

  def label(f, key) do
    binding = bindings(f)[key]
    source = Enum.find_value(f.sources, fn {_, s} -> if s.binding == binding, do: s.name end)

    source || synthetic_label(binding, key)
  end

  defp synthetic_label(%{"synthetic" => true} = binding, key) do
    Map.get(
      %{
        "months" => "Contract months",
        "indefinite" => "Indefinite TA",
        "rate" => if(binding["unit"] == "EUR/day", do: "Day rate", else: "Monthly rate")
      },
      key,
      "Unavailable field"
    )
  end

  defp synthetic_label(_, _), do: "Unavailable field"

  def edit(f, "add-year") when length(f.rows) < 32 do
    prev = List.last(f.rows)
    year = if prev, do: integer(prev["year"]) + 1, else: 2026

    key =
      Enum.find_value(0..32, fn i ->
        candidate = "year_#{i}"
        if Enum.all?(f.rows, &(&1["key"] != candidate)), do: candidate
      end)

    row = %{
      "key" => key,
      "source" => if(prev, do: prev["source"], else: "fte"),
      "year" => to_string(year),
      "version" => "1",
      "unit" => if(prev, do: prev["unit"], else: "day"),
      "from" => "#{year}-01-01",
      "through" => "#{year}-12-31",
      "value" => ""
    }

    %{f | rows: f.rows ++ [row]}
  end

  def edit(f, "remove-year:" <> i), do: %{f | rows: List.delete_at(f.rows, integer(i))}

  def edit(f, "remove-case:" <> i) when length(f.cases) > 1,
    do: %{f | cases: List.delete_at(f.cases, integer(i))}

  def edit(f, "add-case") when length(f.cases) < 20, do: %{f | cases: f.cases ++ [f.trial]}
  def edit(_, _), do: throw(:invalid)

  defp integer(s) when byte_size(s) in 1..19 do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> throw(:invalid)
    end
  end

  defp integer(_), do: throw(:invalid)

  def encode(f, trial?) do
    b = bindings(f)

    rows =
      Map.new(f.rows, fn row ->
        {row["key"],
         row
         |> Map.delete("key")
         |> Map.update!("version", &integer/1)
         |> Map.update!("year", &integer/1)}
      end)

    if map_size(rows) != length(f.rows), do: throw(:invalid)

    cases =
      for c <- if(trial?, do: [f.trial], else: f.cases) do
        inputs =
          Map.new(b, fn {key, source} ->
            v = c["inputs"][key]
            {key, if(v == "", do: nil, else: value(source["unit"], v))}
          end)

        expected =
          if trial? or c["expected"] == "unknown",
            do: "unknown",
            else: value(f.unit, c["expected"])

        %{date: c["date"], inputs: inputs, expected: expected}
      end

    Jason.encode!(%{
      format: "v1",
      evaluator: 1,
      expression_version: integer(f.version),
      unit: f.unit,
      expression: Jason.encode!(%{format: "v1", root: tree(f.nodes, "r")}),
      bindings: b,
      parameters: rows,
      cases: cases
    })
  end

  defp tree(nodes, path) do
    case nodes[path] do
      %{"ref" => name} ->
        %{ref: name}

      %{"choice" => "constant", "unit" => u, "value" => v} ->
        %{unit: u, value: value(u, v)}

      %{"choice" => op} ->
        %{
          op: op,
          args: for(i <- 1..if(op == "if", do: 3, else: 2), do: tree(nodes, path <> to_string(i)))
        }
    end
  end
end
