defmodule Crm.CustomValueFormatTest do
  use ExUnit.Case, async: true
  alias Crm.CustomValues.Value
  alias Crm.CustomFields.Rules

  defp valid(type, raw, c \\ "{}"),
    do:
      Value.valid?(
        %{"field_type" => type, "constraints" => c},
        ~s|{"type":"#{type}","value":#{raw}}|
      )

  test "inclusive bounds preserve every decimal digit during definition and revision" do
    c = ~s|{"min":1.000000000000000001,"max":1.000000000000000002}|
    assert valid("number", "1.000000000000000001", c)
    refute valid("number", "1.0", c)
    refute valid("number", "1.000000000000000003", c)
    refute Rules.valid?(:number, ~s|{"min":1.000000000000000002,"max":1.000000000000000001}|)
    refute Rules.compatible?(:number, c, ~s|{"max":1.000000000000000001}|)
  end

  test "money has integer micros, exact currency and unique nested keys" do
    c = ~s|{"currency":"EUR","max":0.000001}|
    assert valid("money", ~s|{"currency_code":"EUR","amount_micros":1}|, c)

    for raw <- [
          ~s|{"currency_code":"EUR","amount_micros":2}|,
          ~s|{"currency_code":"EUR","amount_micros":1.0}|,
          ~s|{"currency_code":"USD","amount_micros":1}|,
          ~s|{"currency_code":"USD","currency_code":"EUR","amount_micros":1}|,
          ~s|{"currency_code":"EUR","amount_micros":1,"extra":false}|
        ] do
      refute valid("money", raw, c)
    end
  end

  test "closed typed input has no coercion" do
    for raw <- [
          "null",
          "0",
          "[]",
          ~s|"false"|,
          ~s|true,"value":false|,
          ~s|false,"extra":0|,
          ~s|false,"type":"boolean"|
        ],
        do: refute(valid("boolean", raw))

    refute valid("date", ~s|"2025-02-29"|)
    refute valid("date", ~s|"20241201"|)
    refute valid("text", ~s|"  "|)
    refute valid("text", ~s|"long"|, ~s|{"max_length":3}|)
    refute valid("text", Jason.encode!(String.duplicate("a", 100_001)))
    assert valid("text", Jason.encode!(String.duplicate("é", 100_000)))
  end
end
