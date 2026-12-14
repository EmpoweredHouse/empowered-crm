defmodule Crm.BookingsTest do
  use ExUnit.Case, async: true
  alias Crm.Bookings.Terms

  @line %{
    "line_id" => "a",
    "basis" => "daily",
    "starts_on" => "2026-01-01",
    "kind" => "ta_position",
    "benchmark_revision" => 1,
    "months" => 3,
    "term" => "fixed",
    "currency_code" => "EUR",
    "amount_micros" => 850_000_000
  }
  test "only bounded closed orders with distinct fields and positions survive decoding" do
    raw = Jason.encode!(%{format: 1, lines: [@line]})

    for n <- [65535, 65536],
        do: assert(Terms.parse(String.pad_trailing(raw, n)) == {:ok, [@line]})

    assert Terms.parse(String.pad_trailing(raw, 65537)) == :invalid

    for bad <- [
          String.replace(raw, "{", "{\"format\":1,", global: false),
          raw <> "x",
          String.replace(raw, "850000000", "0.1"),
          "null",
          "{"
        ] do
      assert Terms.parse(bad) == :invalid
    end

    for bad <- [
          %{"line_id" => " "},
          %{"x" => nil},
          %{"kind" => "fixed_project"},
          %{"months" => 1201},
          %{"currency_code" => "ZZZ"},
          %{"term" => "indefinite"},
          %{"amount_micros" => 9_223_372_036_854_775_808}
        ] do
      assert Terms.parse(Jason.encode!(%{format: 1, lines: [Map.merge(@line, bad)]})) == :invalid
    end
  end

  test "exact daily arithmetic, capped projects and indefinite TA" do
    days = %{"2026" => 227}
    assert Terms.amount(@line, days) == 48_237_500_000
    assert Terms.amount(%{@line | "amount_micros" => 1}, days) == :incomplete
    assert Terms.amount(%{@line | "months" => 15}, days) == 192_950_000_000
    assert Terms.amount(Map.delete(@line, "months"), days) == 192_950_000_000
    assert Terms.amount(%{@line | "basis" => "monthly", "months" => 15}, days) == 10_200_000_000

    assert Terms.amount(%{@line | "amount_micros" => 9_223_372_036_854_775_807}, days) ==
             :incomplete
  end
end
