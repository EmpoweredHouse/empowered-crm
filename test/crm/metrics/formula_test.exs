defmodule Crm.Metrics.FormulaTest do
  use CrmWeb.ApiCase
  alias Crm.Metrics.Formula
  alias EhosContract.Auth.Testing

  @grants ~w(crm.find_metric crm.list_metrics crm.list_companies crm.find_company crm.find_custom_field crm.list_company_custom_values)
  @rate %{"unit" => "EUR/month", "value" => "20000000000"}
  @months %{"ref" => "months"}
  @amount %{"unit" => "EUR", "value" => "20000000000"}

  test "confirmed months, zero, cleared and never entered have distinct meanings" do
    for {value, result} <- [
          {"3", {:ok, "EUR", 60_000_000_000}},
          {"0", {:ok, "EUR", 0}},
          {:cleared, :unknown},
          {:never, :unknown}
        ] do
      snapshot = order(value)
      assert evaluate(snapshot) == result
    end
  end

  test "a fractional micro cannot be rounded away" do
    assert evaluate(pin(op("/", @amount, number("3")))) == :calculation_error
  end

  test "ratios, exact decimals and bounded fractions preserve precision" do
    assert evaluate(pin(op("*", @amount, number("0.15")))) == {:ok, "EUR", 3_000_000_000}

    assert evaluate(pin(op("*", op("/", @amount, number("3")), number("3")))) ==
             {:ok, "EUR", 20_000_000_000}

    assert scalar(op("+", number("0.1"), number("0.2"))) == {:ok, "ratio", "0.3"}
    assert scalar(op("/", number("1"), number("-8"))) == {:ok, "ratio", "-0.125"}
    assert scalar(op("/", number("1"), number("3"))) == :calculation_error
    max = String.duplicate("9", 38)
    assert scalar(number(max)) == {:ok, "ratio", max}
    assert scalar(op("*", op("+", number(max), number("1")), number("0"))) == :calculation_error
    assert scalar(op("/", op("/", number("1"), number(max)), number("10"))) == :calculation_error
    assert scalar(number("0.000000000001")) == {:ok, "ratio", "0.000000000001"}

    for bad <- [max <> "9", "0.0000000000001", "3e999999999", "NaN", "01", 3, 0.1, nil] do
      assert scalar(number(bad)) == :invalid
    end

    largest = %{@amount | "value" => "9223372036854775807"}
    assert evaluate(pin(op("+", largest, @amount))) == :calculation_error
    assert evaluate(pin(%{@amount | "value" => "1.5"})) == :invalid
  end

  test "comparisons and extrema require compatible dimensions" do
    usd = %{@amount | "unit" => "USD"}
    assert scalar(op("+", op("/", usd, usd), op("/", @amount, @amount))) == :invalid
    a = number("1.2")
    b = number("1.3")

    for {op, expected} <- [
          {"<", true},
          {"<=", true},
          {">", false},
          {">=", false},
          {"==", false},
          {"!=", true}
        ] do
      assert evaluate(pin(op(op, a, b), %{}, "boolean")) == {:ok, "boolean", expected}
    end

    assert scalar(op("-", op("max", a, b), op("min", a, b))) == {:ok, "ratio", "0.1"}

    for op <- ~w(+ - min max == < > >= <= != * /) do
      assert evaluate(
               pin(
                 op(op, @amount, %{@amount | "unit" => "USD"}),
                 %{},
                 if(op == "/", do: "ratio", else: "EUR")
               )
             ) == :invalid
    end

    for bad <- [
          op("*", @amount, @amount),
          op("+", @amount, @rate),
          op("*", @rate, %{"unit" => "day", "value" => "1"}),
          %{@amount | "unit" => "€"},
          number("1")
        ] do
      assert evaluate(pin(bad)) == :invalid
    end
  end

  test "a versioned benchmark remains reproducible when a later benchmark appears" do
    parameter = %{
      kind: :parameter,
      version: 1,
      unit: "day/month",
      value: "20",
      year: 2026,
      source: "policy",
      from: ~D[2026-03-01],
      through: ~D[2026-03-31]
    }

    rate = %{"unit" => "EUR/day", "value" => "500000000"}
    root = op("*", op("*", rate, %{"ref" => "days-v1"}), @months)
    p = pin(root, Map.put(order("3").inputs, "days-v1", parameter))
    newer = put_in(p.inputs["days-v2"], %{parameter | version: 2, value: "22"})
    assert evaluate(p) == {:ok, "EUR", 30_000_000_000}
    assert Formula.evaluate(p, newer, actor()) == {:ok, "EUR", 30_000_000_000}
    assert Formula.evaluate(p, order("3"), actor()) == :unavailable

    for key <- Map.keys(parameter) do
      assert evaluate(put_in(p.inputs["days-v1"], Map.delete(parameter, key))) == :unavailable
    end

    for change <- [
          %{value: "21"},
          %{version: 2},
          %{unit: "day"},
          %{year: 2025},
          %{source: "new"},
          %{through: ~D[2026-03-30]}
        ] do
      assert Formula.evaluate(
               p,
               put_in(p.inputs["days-v1"], Map.merge(parameter, change)),
               actor()
             ) == :unavailable
    end

    for date <- [nil, ~D[2026-02-28], ~D[2026-04-01], ~D[2027-03-01]] do
      assert evaluate(%{p | date: date}) == :unavailable
    end

    assert evaluate(%{p | date: ~D[2026-03-31]}) == {:ok, "EUR", 30_000_000_000}
  end

  test "authorization covers both branches while arithmetic follows the condition" do
    p = order("3")
    calculated = op("*", @rate, @months)
    failure = op("/", @amount, number("0"))
    condition = op(">", number("3"), number("2"))
    selected = pin(branch(condition, calculated, failure), p.inputs)
    assert evaluate(selected) == {:ok, "EUR", 60_000_000_000}
    assert evaluate(pin(branch(condition, @amount, number("1")))) == :invalid
    assert evaluate(pin(branch(number("1"), @amount, @amount))) == :invalid
    assert evaluate(pin(branch(condition, @amount, @months))) == :unavailable
    denied = actor(@grants -- ["crm.find_custom_field"])
    hidden = pin(branch(condition, failure, calculated), p.inputs)
    assert Formula.validate(hidden, hidden, denied) == :unavailable
    assert Formula.evaluate(hidden, hidden, denied) == :unavailable
    assert evaluate(hidden) == :calculation_error

    assert evaluate(pin(branch(op("<", number("3"), number("2")), failure, @amount))) ==
             {:ok, "EUR", 20_000_000_000}

    unknown = order(:cleared).inputs

    for root <- [
          op("+", failure, calculated),
          op("+", calculated, failure),
          op("/", calculated, number("0"))
        ] do
      assert evaluate(pin(root, unknown)) == :calculation_error
    end

    assert evaluate(pin(branch(op("==", calculated, @amount), failure, @amount), unknown)) ==
             :unknown
  end

  test "stale or erased evidence yields only unavailable, then fresh evidence recovers" do
    p = order("3")
    reader = actor()
    assert Formula.validate(p, p, reader) == :ok

    for change <- [
          %{version: 2},
          %{expression_version: 2},
          %{expression: pin(@amount).expression},
          %{evaluator: 2},
          %{metric: "other"},
          %{record: "other"},
          %{lifecycle: 2},
          %{revision: 4},
          %{date: ~D[2026-04-01]},
          %{state: :disabled},
          %{scope: "public"},
          %{erased: true},
          %{inputs: %{}}
        ] do
      assert Formula.evaluate(p, Map.merge(p, change), reader) == :unavailable
    end

    for change <- [
          %{state: :archived},
          %{erased: true},
          %{lifecycle: 2},
          %{version: 2},
          %{revision: 3},
          %{value: "999"}
        ] do
      current = update_in(p.inputs["months"], &Map.merge(&1, change))
      assert Formula.evaluate(p, current, reader) == :unavailable
    end

    assert evaluate(put_in(p.inputs["months"].erased, true)) == :unavailable
    assert evaluate(%{p | erased: true}) == :unavailable
    assert evaluate(%{p | scope: "public"}) == :unavailable
    assert Formula.evaluate(p, p, actor()) == {:ok, "EUR", 60_000_000_000}
  end

  test "a calculation neither records decisions nor appends business facts" do
    reader = actor()
    p = order("3")
    before = counts()
    assert Formula.validate(p, p, reader) == :ok
    assert Formula.evaluate(p, p, reader) == {:ok, "EUR", 60_000_000_000}
    assert Formula.evaluate(p, p, actor([])) == :unavailable
    assert counts() == before
  end

  test "current credentials agree with unrestricted metric, directory and field policy" do
    p = order("3")
    assert Formula.validate(p, p, actor()) == :ok

    for grant <- @grants,
        reader <- [
          actor(@grants -- [grant]),
          actor(@grants, %{grant => %{"company_id" => ["order"]}})
        ] do
      refute Crm.Metrics.permits?(reader, "crm.find_metric") and
               Crm.Metrics.permits?(reader, "crm.list_metrics") and
               Crm.CustomValues.allowed?(reader, :company, :current)

      assert Formula.evaluate(p, p, reader) == :unavailable
    end

    opportunity = %{p | kind: :opportunity}
    assert Formula.evaluate(opportunity, opportunity, actor()) == :unavailable

    grants =
      ~w(crm.find_metric crm.list_metrics crm.list_opportunities crm.find_opportunity crm.find_custom_field crm.list_opportunity_custom_values)

    assert Formula.evaluate(opportunity, opportunity, actor(grants)) ==
             {:ok, "EUR", 60_000_000_000}

    assert Formula.evaluate(p, p, nil) == :unavailable
    assert Formula.evaluate(p, p, actor()) == {:ok, "EUR", 60_000_000_000}
  end

  test "only closed v1 trees referencing terminal sources are admitted" do
    p = pin(@amount)

    for json <- [
          "{",
          p.expression <> "{}",
          String.replace(p.expression, "v1", "v2"),
          String.replace(p.expression, "{", "{\"format\":\"v1\",", global: false),
          String.replace(p.expression, "\"unit\"", "\"u\\u006eit\":\"USD\",\"unit\""),
          String.replace(p.expression, "\"root\"", "\"extra\":true,\"root\"")
        ] do
      assert evaluate(%{p | expression: json}) == :invalid
    end

    for root <- [
          Map.put(@amount, "extra", true),
          op("eval", @amount, @amount),
          %{"op" => "clock", "args" => []},
          %{"ref" => ""},
          %{"ref" => "months", "fallback" => @amount},
          %{"op" => "+", "args" => [@amount]}
        ] do
      assert evaluate(pin(root)) == :invalid
    end

    for inputs <- [
          %{"total" => order("3").inputs["months"]},
          %{"total" => %{ref: "b"}, "b" => %{ref: "total"}}
        ] do
      assert evaluate(pin(%{"ref" => "total"}, inputs)) == :unavailable
    end

    assert evaluate(pin(@months, %{"months" => %{ref: "b"}, "b" => %{ref: "months"}})) ==
             :unavailable
  end

  test "byte, depth, node and evaluation budgets include the boundary" do
    p = pin(@amount)
    json = String.pad_leading(p.expression, 16_384)
    assert evaluate(%{p | expression: json}) == {:ok, "EUR", 20_000_000_000}
    assert evaluate(%{p | expression: " " <> json}) == :invalid
    deep = Enum.reduce(1..15, number("1"), fn _, acc -> op("+", acc, number("1")) end)
    assert scalar(deep) == {:ok, "ratio", "16"}
    assert scalar(op("+", deep, number("1"))) == :invalid
    # 63 leaves, 62 sums, one condition, one test and one alternative.
    full =
      branch(
        %{"unit" => "boolean", "value" => true},
        sum(List.duplicate(number("1"), 63)),
        number("0")
      )

    assert scalar(full) == {:ok, "ratio", "63"}
    assert scalar(sum(List.duplicate(number("1"), 65))) == :invalid
  end

  test "32 distinct inputs can repeat but a 33rd cannot be supplied" do
    field = order("3").inputs["months"]
    inputs = Map.new(1..32, &{"m#{&1}", field})
    refs = Enum.map(Map.keys(inputs), &%{"ref" => &1})
    assert evaluate(pin(sum([hd(refs) | refs]), inputs, "month")) == {:ok, "month", "99"}
    extra = sum([%{"ref" => "extra"} | refs])
    assert evaluate(pin(extra, inputs, "month")) == :invalid
    assert evaluate(pin(extra, Map.put(inputs, "extra", field), "month")) == :unavailable
  end

  defp counts do
    for table <- ["ehos_contract_auth_decisions", "ehos_contract_events"],
        do: Crm.Repo.aggregate(table, :count)
  end

  defp sum([x]), do: x

  defp sum(xs) do
    {left, right} = Enum.split(xs, div(length(xs), 2))
    op("+", sum(left), sum(right))
  end

  defp scalar(expr), do: evaluate(pin(expr, %{}, "ratio"))
  defp branch(condition, yes, no), do: %{"op" => "if", "args" => [condition, yes, no]}

  defp order(value) do
    field = %{
      kind: :field,
      unit: "month",
      version: 1,
      revision: if(value == :never, do: 0, else: 2),
      lifecycle: 1,
      state: :active,
      erased: false,
      value: value
    }

    pin(op("*", @rate, @months), %{"months" => field})
  end

  defp pin(root, inputs \\ %{}, unit \\ "EUR") do
    %{
      expression: JSON.encode!(%{format: "v1", root: root}),
      expression_version: 1,
      evaluator: 1,
      metric: "total",
      version: 1,
      revision: 3,
      scope: "explicit_grants",
      state: :active,
      unit: unit,
      record: "order",
      kind: :company,
      lifecycle: 1,
      erased: false,
      date: ~D[2026-03-01],
      inputs: inputs
    }
  end

  defp number(value), do: %{"unit" => "ratio", "value" => value}
  defp op(name, a, b), do: %{"op" => name, "args" => [a, b]}

  defp actor(grants \\ @grants, scopes \\ %{}) do
    {:ok, actor} = EhosContract.Auth.verify(Testing.credential("reader", grants, scopes))
    actor
  end

  defp evaluate(snapshot), do: Formula.evaluate(snapshot, snapshot, actor())
end
