defmodule Crm.Metrics.Package do
  @moduledoc "Closed synthetic formula packages. Money and expectations are strings of millionths."
  alias Crm.Metrics.Formula
  alias Crm.Metrics.Formula.Quantity

  def digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  def ids(bytes) do
    {:ok, p} = decode(bytes)
    field_ids(p)
  end

  defp field_ids(p) do
    for({_, %{"field_id" => id}} <- p["bindings"], do: id) |> Enum.sort()
  end

  def decode(bytes) when byte_size(bytes) <= 131_072 do
    with {%{
            "format" => "v1",
            "evaluator" => 1,
            "expression_version" => v,
            "expression" => x,
            "unit" => u,
            "bindings" => b,
            "parameters" => p,
            "cases" => cases
          } = pkg, nil, ""}
         when map_size(pkg) == 8 and is_binary(x) and is_binary(u) and is_map(b) and is_map(p) and
                is_list(cases) <-
           JSON.decode(bytes, nil,
             object_finish: &unique/2,
             float: fn _ -> throw(:invalid) end,
             integer: &integer/1
           ),
         true <- version?(v) and length(cases) in 1..20 and map_size(b) + map_size(p) <= 32,
         true <-
           Enum.all?(Map.keys(b) ++ Map.keys(p), &identifier?/1) and
             Enum.all?(Map.keys(b), &(!Map.has_key?(p, &1))) do
      {:ok, pkg}
    else
      _ -> :invalid
    end
  catch
    :invalid -> :invalid
  end

  def decode(_), do: :invalid

  defp integer(s) when byte_size(s) <= 19, do: String.to_integer(s)
  defp integer(_), do: throw(:invalid)

  defp unique(pairs, acc) do
    m = Map.new(pairs)
    if map_size(m) != length(pairs), do: throw(:invalid)
    {m, acc}
  end

  defp identifier?(s), do: is_binary(s) and Regex.match?(~r/\A[a-z][a-z0-9_]{0,47}\z/, s)
  defp version?(v), do: is_integer(v) and v in 1..9_223_372_036_854_775_807

  def review(bytes, key, output) do
    with {:ok, p} <- decode(bytes),
         true <- output?(p["unit"], to_string(output)),
         true <- Enum.all?(p["bindings"], fn {_, b} -> binding?(b, key) end),
         ids = field_ids(p),
         true <- Enum.uniq(ids) == ids,
         true <- valid_parameters?(p["parameters"]) do
      series = series(p)
      results = Enum.map(p["cases"], &example(&1, p, series))

      passed =
        Enum.all?(results, & &1.pass) and Enum.any?(results, &(&1.actual != "unknown")) and
          mandatory?(key, p)

      {:ok,
       %{passed: passed, results: results, bindings: p["bindings"], parameters: p["parameters"]}}
    else
      _ -> :invalid
    end
  catch
    :invalid -> :invalid
  end

  defp output?(u, "money"), do: match?({c, {1, 0, 0}} when is_binary(c), Quantity.unit(u))
  defp output?(u, "number"), do: u in ~w(day month ratio day/month)
  defp output?(u, "percent"), do: u == "ratio"
  defp output?(_, _), do: false

  defp binding?(%{"field_id" => id, "version" => v, "unit" => u} = b, _) when map_size(b) == 3,
    do: Crm.CustomFields.Rules.id?(id) and version?(v) and Quantity.unit(u) != :invalid

  defp binding?(%{"synthetic" => true, "unit" => u} = b, k) when map_size(b) == 2,
    do: k in ~w(abv arr) and Quantity.unit(u) != :invalid

  defp binding?(_, _), do: false

  defp valid_parameters?(params) do
    Enum.all?(params, fn {_, p} -> parameter?(p) end) and
      Enum.uniq_by(Map.values(params), &{&1["source"], &1["year"]}) |> length() ==
        map_size(params)
  end

  defp parameter?(
         %{
           "year" => y,
           "source" => s,
           "version" => v,
           "unit" => u,
           "value" => val,
           "from" => a,
           "through" => b
         } = p
       )
       when map_size(p) == 7 do
    first = date(a)
    last = date(b)

    version?(v) and identifier?(s) and u in ~w(day day/month) and first.year == y and
      last.year == y and Date.compare(first, last) != :gt and
      match?({n, _} when n > 0, Quantity.parse(Quantity.unit(u), val))
  end

  defp parameter?(_), do: false

  defp date(s) when is_binary(s) do
    case Date.from_iso8601(s) do
      {:ok, %Date{year: y} = d} when y > 0 -> d
      _ -> throw(:invalid)
    end
  end

  defp date(_), do: throw(:invalid)

  # A v1 reference names one row. Other years share its source, never its value.
  defp series(%{"parameters" => params}) when map_size(params) == 0, do: %{}

  defp series(p) do
    refs = Formula.references(p["expression"])

    p["parameters"]
    |> Enum.group_by(fn {_, row} -> row["source"] end)
    |> Map.new(fn {source, entries} ->
      keys = Enum.map(entries, &elem(&1, 0))
      aliases = Enum.uniq([source | keys]) |> Enum.filter(&MapSet.member?(refs, &1))
      rows = Enum.map(entries, &elem(&1, 1))

      with [name] <- aliases,
           false <- Map.has_key?(p["bindings"], name),
           [_] <- Enum.uniq_by(rows, & &1["unit"]) do
        {name, Map.new(rows, &{&1["year"], &1})}
      else
        _ -> throw(:invalid)
      end
    end)
    |> unique_series(p["parameters"])
  end

  defp unique_series(groups, params) do
    if Enum.sum_by(groups, fn {_, years} -> map_size(years) end) != map_size(params),
      do: throw(:invalid)

    groups
  end

  defp example(%{"date" => s, "inputs" => values, "expected" => expected} = c, p, series)
       when map_size(c) == 3 and is_map(values) do
    d = date(s)
    u = p["unit"]
    if map_size(values) != map_size(p["bindings"]), do: throw(:invalid)

    inputs =
      Map.new(p["bindings"], fn {k, b} ->
        v = Map.get(values, k, :missing)
        if v == :missing, do: throw(:invalid)
        {k, %{unit: b["unit"], value: if(is_nil(v), do: :never, else: v)}}
      end)

    params =
      Map.new(series, fn {k, years} ->
        b = years[d.year] || throw(:invalid)

        if Date.compare(d, date(b["from"])) == :lt or
             Date.compare(d, date(b["through"])) == :gt,
           do: throw(:invalid)

        {k, %{unit: b["unit"], value: b["value"]}}
      end)

    if expected != "unknown" and Quantity.parse(Quantity.unit(u), expected) == :invalid,
      do: throw(:invalid)

    actual = answer(Formula.synthetic(p["expression"], u, Map.merge(inputs, params)))

    %{
      date: s,
      expected: expected,
      actual: actual,
      display: Quantity.display(u, actual),
      pass: actual == expected
    }
  end

  defp example(_, _, _), do: throw(:invalid)

  defp answer({:ok, _, v}), do: to_string(v)
  defp answer(:unknown), do: "unknown"
  defp answer(:calculation_error), do: "error"
  defp answer(_), do: throw(:invalid)

  defp mandatory?("abv", %{"bindings" => %{"rate" => %{"unit" => "EUR/day"}}} = p),
    do: p["unit"] == "EUR" and required_daily?(p)

  defp mandatory?(k, p) when k in ~w(abv arr),
    do: p["unit"] == "EUR" and Enum.all?(cases(k), &(&1 in p["cases"]))

  defp mandatory?(_, _), do: true

  defp required_daily?(p) do
    # The required scenarios stay fixed. A revised calendar changes their correct amounts.
    with [{_, years}] <- Map.to_list(series(p)) do
      Enum.all?(daily_cases(), fn c ->
        row = years[date(c["date"]).year]

        row && row["unit"] == "day" &&
          Map.put(c, "expected", daily_expected(c, row)) in p["cases"]
      end)
    else
      _ -> false
    end
  end

  defp daily_expected(%{"inputs" => %{"months" => nil, "indefinite" => false}}, _), do: "unknown"

  defp daily_expected(c, row) do
    months = c["inputs"]["months"]
    days = Quantity.parse(Quantity.unit("day"), row["value"])
    term = if months, do: min(String.to_integer(months), 12), else: 12
    annual = Quantity.calculate("*", days, {850_000_000, 1})
    Quantity.finish("EUR", Quantity.calculate("*", annual, {term, 12})) |> answer()
  end

  def template(key, :money), do: template(key)

  def template(key, _) do
    expr = Jason.encode!(%{format: "v1", root: %{unit: "ratio", value: "0.15"}})

    template(key)
    |> Jason.decode!()
    |> Map.merge(%{"unit" => "ratio", "expression" => expr, "cases" => [sample(%{}, "0.15")]})
    |> Jason.encode!()
  end

  def template(key) do
    twelve = %{unit: "month", value: "12"}

    months = %{
      op: "if",
      args: [%{ref: "indefinite"}, twelve, %{op: "min", args: [%{ref: "months"}, twelve]}]
    }

    {rate, term, bindings} =
      case key do
        "abv" ->
          {%{ref: "rate"}, months,
           %{
             rate: synthetic("EUR/month"),
             indefinite: synthetic("boolean"),
             months: synthetic("month")
           }}

        "arr" ->
          {%{ref: "rate"}, twelve, %{rate: synthetic("EUR/month")}}

        _ ->
          {%{unit: "EUR/month", value: "20000000000"}, %{unit: "month", value: "3"}, %{}}
      end

    expr = Jason.encode!(%{format: "v1", root: %{op: "*", args: [rate, term]}})

    Jason.encode!(
      %{
        format: "v1",
        evaluator: 1,
        expression_version: 1,
        unit: "EUR",
        expression: expr,
        bindings: bindings,
        parameters: %{},
        cases: cases(key)
      },
      pretty: true
    )
  end

  def day_template do
    p = Jason.decode!(template("abv"))
    term = Jason.decode!(p["expression"])["root"]["args"] |> List.last()
    annual = %{op: "*", args: [%{ref: "rate"}, %{ref: "fte"}]}
    monthly = %{op: "/", args: [annual, %{unit: "month", value: "12"}]}
    expression = Jason.encode!(%{format: "v1", root: %{op: "*", args: [monthly, term]}})

    rows =
      for {year, value} <- [{2026, "227"}, {2027, "228"}], into: %{} do
        {"fte_#{year}",
         %{
           source: "fte",
           year: year,
           value: value,
           unit: "day",
           version: 1,
           from: "#{year}-01-01",
           through: "#{year}-12-31"
         }}
      end

    p
    |> put_in(["bindings", "rate", "unit"], "EUR/day")
    |> Map.merge(%{"expression" => expression, "parameters" => rows, "cases" => daily_cases()})
    |> Jason.encode!()
  end

  defp daily_cases do
    for {date, months, indefinite, expected} <- [
          {"2026-12-01", nil, true, "192950000000"},
          {"2026-12-01", "15", false, "192950000000"},
          {"2026-12-01", "0", false, "0"},
          {"2026-12-01", nil, false, "unknown"},
          {"2026-12-31", "3", false, "48237500000"},
          {"2027-01-01", "3", false, "48450000000"}
        ] do
      %{
        "date" => date,
        "inputs" => %{"rate" => "850000000", "months" => months, "indefinite" => indefinite},
        "expected" => expected
      }
    end
  end

  defp synthetic(u), do: %{synthetic: true, unit: u}

  defp cases("abv") do
    for {months, indefinite, total} <- [
          {"3", false, "60000000000"},
          {nil, true, "240000000000"},
          {"15", false, "240000000000"},
          {"0", false, "0"},
          {nil, false, "unknown"}
        ] do
      sample(%{"rate" => "20000000000", "indefinite" => indefinite, "months" => months}, total)
    end
  end

  defp cases("arr"), do: [sample(%{"rate" => "20000000000"}, "240000000000")]
  defp cases(_), do: [sample(%{}, "60000000000")]

  defp sample(inputs, total),
    do: %{"date" => "2026-12-01", "inputs" => inputs, "expected" => total}
end
