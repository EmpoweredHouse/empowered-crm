defmodule Crm.DirectoryPageTest do
  use Crm.DataCase, async: true

  alias Crm.{DirectoryFilters, DirectoryPage}

  test "SQL and fixtures distinguish missing values from false, zero and another currency" do
    catalogue = %{company: %{"count" => :count, "active" => :boolean, "price" => :money}}

    columns = %{
      "count" => dynamic([r], r.count),
      "active" => dynamic([r], r.active),
      "price" => {dynamic([r], r.amount), dynamic([r], r.code)}
    }

    source = [
      %{id: 1, count: nil, active: nil, amount: nil, code: nil},
      %{id: 2, count: 0, active: false, amount: 0, code: "EUR"},
      %{id: 3, count: 1, active: true, amount: 1, code: "USD"}
    ]

    types = %{id: :integer, count: :integer, active: :boolean, amount: :integer, code: :string}

    fixtures =
      for row <- source do
        money = if row.code, do: %{"currency_code" => row.code, "amount_micros" => row.amount}
        {row.id, %{"count" => row.count, "active" => row.active, "price" => money}}
      end

    for {field, value} <- [
          {"count", 0},
          {"active", false},
          {"price", %{"amount_micros" => 0, "currency_code" => "EUR"}}
        ],
        filter <- [
          %{"field" => field, "op" => "unknown"},
          %{"field" => field, "op" => "eq", "value" => value}
        ] do
      {:ok, tree} = DirectoryFilters.validate(:company, filter, catalogue)
      {:ok, matches} = DirectoryFilters.compile(:company, filter, catalogue)
      expected = for {id, fixture} <- fixtures, matches.(fixture), do: id
      predicate = DirectoryPage.predicate(tree, columns)
      query = from r in values(source, types), where: ^predicate, select: r.id
      assert Repo.all(query, log: false) == expected
    end
  end
end
