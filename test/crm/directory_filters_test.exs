defmodule Crm.DirectoryFiltersTest do
  use ExUnit.Case, async: true

  alias Crm.DirectoryFilters

  @catalogue %{
    company: %{
      "name" => :text,
      "employees" => :count,
      "icp" => :boolean,
      "rating" => :rating,
      "abv" => :money,
      "custom:42" => {:choice, ["a", "b"]},
      "custom:43" => :date,
      "custom:44" => :number,
      "custom:45" => :retired
    },
    person: %{"surname" => :text}
  }

  describe "compile/3" do
    test "matches a nested disjunction inside a conjunction on authorized fixtures" do
      filter = %{
        "and" => [
          leaf("name", "contains", "Ó%"),
          %{"or" => [leaf("employees", "gte", 10), leaf("custom:42", "eq", "b")]}
        ]
      }

      {:ok, matches} = compile(filter)
      assert matches.(%{"name" => "kró%", "employees" => 10})
      assert matches.(%{"name" => "kró%", "custom:42" => "b"})
      refute matches.(%{"name" => "kró%", "employees" => 9})
      refute matches.(%{"name" => "król", "employees" => 11})
    end

    test "handles dates, signed numbers, ratings and person fields" do
      for {field, op, expected, actual} <- [
            {"custom:43", "lt", "2024-03-01", "2024-02-29"},
            {"custom:44", "lte", -1.5, -2},
            {"rating", "gt", 1, 5}
          ] do
        {:ok, matches} = compile(leaf(field, op, expected))
        assert matches.(%{field => actual})
        refute matches.(%{field => "invalid"})
      end

      {:ok, matches} =
        DirectoryFilters.compile(:person, leaf("surname", "eq", "Test"), @catalogue)

      assert matches.(%{"surname" => "Test"})
    end

    test "missing and nil differ from confirmed false and zero" do
      for {field, value} <- [{"icp", false}, {"employees", 0}, {"abv", money("EUR", 0)}] do
        {:ok, unknown} = compile(%{"field" => field, "op" => "unknown"})
        {:ok, equal} = compile(leaf(field, "eq", value))
        assert unknown.(%{})
        assert unknown.(%{field => nil})
        refute unknown.(%{field => value})
        assert equal.(%{field => value})
        refute equal.(%{})
      end
    end

    test "compares integer micros only in the same currency" do
      {:ok, matches} = compile(leaf("abv", "gt", money("EUR", 9_007_199_254_740_992)))
      assert matches.(%{"abv" => money("EUR", 9_007_199_254_740_993)})
      refute matches.(%{"abv" => money("USD", 9_007_199_254_740_993)})
      refute matches.(%{"abv" => money("EUR", 1)})
    end

    test "rejects inaccessible and retired fields even behind decisive branches" do
      for field <- ["surname", "secret", "custom:45", "custom:99", "Label", :name],
          group <- ["and", "or"] do
        assert compile(%{
                 group => [leaf("icp", "eq", true), %{"field" => field, "op" => "unknown"}]
               }) ==
                 {:error, :invalid_filter}
      end
    end

    test "rejects missing catalogues, excessive identifiers and malformed binary data" do
      key = String.duplicate("x", 129)
      filter = leaf(key, "eq", true)

      assert DirectoryFilters.compile(:company, filter, %{company: %{key => :boolean}}) ==
               {:error, :invalid_filter}

      assert DirectoryFilters.compile(:company, filter, %{}) == {:error, :invalid_filter}
      assert compile(leaf("custom:43", "eq", <<0::79>>)) == {:error, :invalid_filter}
      assert compile(leaf("abv", "eq", money(<<0::23>>, 0))) == {:error, :invalid_filter}
    end

    test "rejects malformed or ambiguous trees and unknown operators" do
      valid = leaf("icp", "eq", false)

      for bad <- [
            nil,
            [],
            %{},
            %{"and" => []},
            %{"or" => valid},
            %{"and" => [valid | "tail"]},
            %{"or" => [valid], "and" => [valid]},
            Map.put(valid, "type", "text"),
            Map.delete(valid, "value"),
            %{valid | "op" => "unknown"},
            %{valid | "op" => "regex"},
            %{valid | "op" => "gt"},
            leaf("name", "lte", "abc")
          ] do
        assert compile(bad) == {:error, :invalid_filter}
      end
    end

    test "rejects invalid values and unsafe coercions" do
      for {field, values} <- [
            {"icp", [0, "false", nil]},
            {"employees", [-1, 1.0, "2", 9_223_372_036_854_775_808]},
            {"rating", [0, 6]},
            {"custom:42", ["c", 1]},
            {"custom:43", ["2025-02-29", "yesterday"]},
            {"custom:44", ["1.2", 1.0e30]},
            {"name", [" ", <<255>>, [], String.duplicate("x", 257)]},
            {"abv",
             [
               money("eur", 1),
               money("EUR", -1),
               money("EUR", 1.0),
               %{"amount_micros" => 1},
               Map.put(money("EUR", 0), "extra", true)
             ]}
          ],
          value <- values do
        assert compile(leaf(field, "eq", value)) == {:error, :invalid_filter}
      end
    end

    test "bounds the entire tree including groups and counts the root at depth one" do
      valid = leaf("name", "eq", String.duplicate("x", 256))
      nested = Enum.reduce(1..4, valid, fn _, child -> %{"and" => [child]} end)
      assert {:ok, _} = compile(nested)
      assert compile(%{"or" => [nested]}) == {:error, :invalid_filter}
      assert {:ok, _} = compile(%{"or" => [%{"and" => [valid]} | List.duplicate(valid, 61)]})

      assert compile(%{"or" => [%{"and" => [valid]} | List.duplicate(valid, 62)]}) ==
               {:error, :invalid_filter}
    end
  end

  defp compile(filter), do: DirectoryFilters.compile(:company, filter, @catalogue)
  defp leaf(field, op, value), do: %{"field" => field, "op" => op, "value" => value}
  defp money(code, amount), do: %{"currency_code" => code, "amount_micros" => amount}
end
