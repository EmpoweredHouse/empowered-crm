defmodule Crm.Metrics.ProposalTest do
  use ExUnit.Case, async: true
  alias Crm.Metrics.{Proposal, Package}
  @rate %{ref: "a"}
  @months %{ref: "b"}
  @year %{unit: "month", value: "12"}
  @times %{op: "*"}

  test "same approved fields support different model expressions beyond one year" do
    bindings = bindings()

    for {tokens, actual} <- [
          {[@rate, @months, @times], "360000000000"},
          {[@rate, @months, @year, %{op: "min"}, @times], "240000000000"}
        ] do
      assert {:ok, bytes, _} = build(tokens, bindings)

      assert {:ok, %{passed: false, results: [%{actual: ^actual, expected: "unknown"}]}} =
               Package.review(bytes, "bookings", :money)
    end
  end

  test "reject extra fields, invented or unused aliases, invalid stacks and unbounded operations" do
    for tokens <- [
          [@rate, @year, @times],
          [@rate, %{ref: "other"}, @times],
          [@rate, @months, %{op: "execute"}],
          [@rate, @months, @times, @times],
          [@rate, @months, @times, @year],
          [@rate, @months, %{op: "*", code: "x"}],
          [@rate, @months, %{unit: "day", value: "12"}, %{op: "min"}, @times],
          [@rate, @months] ++
            List.duplicate(@year, 5) ++ List.duplicate(%{op: "min"}, 5) ++ [@times]
        ] do
      assert build(tokens) == :invalid
    end
  end

  defp bindings do
    Map.new([{"rate", "EUR/month"}, {"months", "month"}], fn {k, u} ->
      {k, %{"unit" => u, "version" => 1, "field_id" => Ecto.UUID.generate()}}
    end)
  end

  defp build(tokens, bindings \\ bindings()) do
    Proposal.build(
      Jason.encode!(%{
        expression: tokens,
        a: "20000",
        b: "18",
        questions: ["Is the rate monthly?"]
      }),
      %{key: "bookings", bindings: bindings}
    )
  end
end
