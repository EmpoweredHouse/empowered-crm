defmodule Crm.Metrics.PackageTest do
  use ExUnit.Case, async: true
  alias Crm.Metrics.Package

  test "synthetic ABV spans December and caps actual months, with zero distinct from unknown" do
    assert {:ok, review} = Package.review(Package.template("abv"), "abv", "money")
    assert review.passed

    assert Enum.map(review.results, & &1.actual) == [
             "60000000000",
             "240000000000",
             "240000000000",
             "0",
             "unknown"
           ]
  end

  test "ARR proposes twelve months with no production source" do
    assert {:ok, %{passed: true, results: [%{actual: "240000000000"}]}} =
             Package.review(Package.template("arr"), "arr", "money")
  end

  test "record lifecycle starts at generation one and cannot overflow" do
    alias Crm.Metrics.Formula.Snapshot
    assert Snapshot.generation(0) == 1
    assert Snapshot.generation(2) == 3
    assert Snapshot.generation(-1) == :unavailable
    assert Snapshot.generation(9_223_372_036_854_775_807) == :unavailable
  end

  test "closed packages refuse duplicates, extra evidence, too many cases and missing mandatory examples" do
    bytes = Package.template("abv")
    p = Jason.decode!(bytes)

    assert :invalid =
             Package.review(
               String.replace_prefix(bytes, "{", ~s({"format":"v1",)),
               "abv",
               "money"
             )

    for invalid <- [
          Map.put(p, "record_id", "subject"),
          Map.put(p, "cases", List.duplicate(hd(p["cases"]), 21)),
          Map.put(p, "evaluator", 2),
          put_in(p, ["bindings", "rate", "unit"], "USD/month")
        ] do
      assert :invalid = Package.review(Jason.encode!(invalid), "abv", "money")
    end

    for examples <- [[hd(p["cases"])], [List.last(p["cases"])]] do
      assert {:ok, %{passed: false}} =
               Package.review(Jason.encode!(Map.put(p, "cases", examples)), "abv", "money")
    end

    assert {:ok, %{passed: true}} =
             Package.review(
               Jason.encode!(
                 Map.put(p, "cases", List.duplicate(p["cases"], 4) |> List.flatten())
               ),
               "abv",
               "money"
             )
  end

  test "day parameters have an inclusive period and cannot drift into another year" do
    expr =
      Jason.encode!(%{
        format: "v1",
        root: %{op: "*", args: [%{unit: "EUR/day", value: "500000000"}, %{ref: "days"}]}
      })

    p = %{
      format: "v1",
      unit: "EUR",
      evaluator: 1,
      expression_version: 1,
      expression: expr,
      bindings: %{},
      parameters: %{
        days: %{
          unit: "day",
          source: "calendar",
          version: 1,
          year: 2026,
          from: "2026-01-01",
          through: "2026-12-31",
          value: "227"
        }
      },
      cases: [%{date: "2026-12-31", inputs: %{}, expected: "113500000000"}]
    }

    assert {:ok, %{passed: true}} = Package.review(Jason.encode!(p), "days", "money")

    assert :invalid =
             Package.review(Jason.encode!(put_in(p.parameters.days.year, 2027)), "days", "money")

    assert :invalid =
             Package.review(
               Jason.encode!(put_in(p.parameters.days.through, "2026-12-30")),
               "days",
               "money"
             )
  end
end
