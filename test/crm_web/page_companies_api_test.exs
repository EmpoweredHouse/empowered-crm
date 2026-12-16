defmodule CrmWeb.PageCompaniesApiTest do
  use CrmWeb.ApiCase

  alias EhosContract.Auth.Testing
  @companies ~w(crm.page_companies crm.list_companies crm.find_company)

  setup do
    %{token: member("anna")}
  end

  test "equal names cross page boundaries once in either direction", %{token: token} do
    same = for _ <- 1..3, do: add(token, %{name: "Beta"})
    first = add(token, %{name: "alpha"})
    missing = add(token, %{})

    for {dir, expected} <- [
          {"asc", [first | Enum.sort(same)]},
          {"desc", Enum.sort(same) ++ [first]}
        ] do
      pages = for n <- 1..3, do: ids(token, %{page: n, page_size: 2, dir: dir})
      assert pages == Enum.chunk_every(expected ++ [missing], 2)
    end
  end

  test "the default page stops at 25 and the largest valid inputs still read one page", %{
    token: token
  } do
    term = String.duplicate("ó", 64)
    filter = Jason.encode!(leaf("name", "eq", term))
    padded = filter <> String.duplicate(" ", 4096 - byte_size(filter))
    companies = Enum.sort(for _ <- 1..26, do: add(token, %{name: term}))
    assert ids(token, %{}) == Enum.take(companies, 25)
    assert ids(token, %{page: 2}) == Enum.drop(companies, 25)
    assert ids(token, %{page_size: 100, q: term, filter: padded}) == companies
    ref = observe()
    assert ids(token, %{filter: padded <> " "}) == []
    refute_received {^ref, _, _}
    assert ids(token, %{page: 1000, page_size: 100}) == []
    assert_received {^ref, _, 0}
  end

  test "every company grant is rechecked before record SQL and a new credential recovers", %{
    token: token
  } do
    id = add(token, %{name: "Lead"})
    reader = Testing.credential("ben", @companies)

    saved = %{
      filter: Jason.encode!(%{"or" => [leaf("company_id", "eq", id), leaf("name", "eq", "Lead")]})
    }

    assert ids(reader, saved) == [id]
    ref = observe()
    assert get(build_conn(), "/api/queries/crm.page_companies").status == 401

    for grant <- @companies, restricted <- restricted(@companies, grant) do
      assert query(restricted, "crm.page_companies", saved).status == 403
    end

    refute_received {^ref, _, _}
    assert ids(Testing.credential("ben", @companies), saved) == [id]
    legacy = Testing.credential("ben", ["crm.list_companies", "crm.find_company"])
    assert [%{"company_id" => ^id}] = rows(query(legacy, "crm.list_companies", %{}))
    assert row(query(legacy, "crm.find_company", %{company_id: id}))["company_id"] == id
  end

  test "duplicate keys invalidate the entire filter before record SQL", %{token: token} do
    id = add(token, %{name: "Lead", annual_revenue: money("EUR", 0)})
    reader = Testing.credential("ben", @companies)
    matching = Jason.encode!(leaf("name", "eq", "Lead"))
    unavailable = Jason.encode!(leaf("industry_id", "eq", "other"))
    valid = ~s({"and":[#{matching}]})
    assert ids(reader, %{filter: valid}) == [id]
    ref = observe()

    for filter <- [
          ~s({"and":[#{matching}],"and":[#{unavailable}]}),
          ~s({"and":[#{unavailable}],"and":[#{matching}]}),
          ~S({"field":"name","field":"industry_id","op":"eq","value":"Lead"}),
          ~S({"field":"industry_id","field":"name","op":"eq","value":"Lead"}),
          ~S({"field":"name","field":"name","op":"eq","value":"Lead"}),
          ~S({"field":"name","fi\u0065ld":"name","op":"eq","value":"Lead"}),
          ~S({"or":[{"and":[{"field":"name","op":"eq","value":"Lead","value":"Other"}]}]}),
          ~S({"field":"annual_revenue","op":"eq","value":{"currency_code":"EUR","amount_micros":0,"amount_micros":1}})
        ] do
      assert ids(reader, %{filter: filter}) == []
    end

    refute_received {^ref, _, _}
    assert ids(reader, %{filter: valid}) == [id]
  end

  test "typed errors and invalid semantics never read records", %{token: token} do
    add(token, %{name: "Lead"})
    ref = observe()

    for args <- [
          %{q: <<0>>},
          %{page: "one"},
          %{dir: "reverse"},
          %{sort: "industry"},
          %{in_trash: "sometimes"}
        ] do
      assert query(token, "crm.page_companies", args).status == 422
    end

    for args <- [
          %{page: 0},
          %{page: 1001},
          %{page_size: -1},
          %{page_size: 101},
          %{q: String.duplicate("ó", 65)},
          %{q: "  "},
          %{filter: "{"},
          %{filter: String.duplicate(" ", 4097)},
          %{filter: ~s({"field":"secret","field":"name","op":"unknown"})}
        ] do
      assert ids(token, args) == []
    end

    for bad <- [
          leaf("industry_id", "eq", "manufacturing"),
          leaf("address", "eq", "x"),
          leaf("custom:42", "eq", true),
          leaf("account_owner_id", "contains", "x"),
          leaf("company_id", "contains", "x"),
          leaf("name", "eq", <<0>>),
          leaf("name", "eq", false)
        ] do
      tree = %{"or" => [leaf("name", "eq", "Lead"), %{"and" => [bad]}]}
      assert ids(token, %{filter: Jason.encode!(tree)}) == []
    end

    refute_received {^ref, _, _}
  end

  test "the page exposes only directory data and sorts by displayed URL, owner ID and added time",
       %{token: token} do
    a =
      add(token, %{
        name: "Zulu",
        domain_name: %{primary_link_url: "b.example", primary_link_label: "Zulu"},
        account_owner_id: "amy",
        address: %{city: "private"},
        annual_revenue: money("EUR", 0)
      })

    b =
      add(token, %{
        name: "Beta",
        domain_name: %{primary_link_url: "https://a.example/path", primary_link_label: "Alpha"},
        account_owner_id: "Ben"
      })

    c = add(token, %{})
    original = row(query(token, "crm.find_company", %{company_id: a}))

    expected =
      Map.take(original, ~w(company_id name domain_name annual_revenue account_owner_id added_at))

    assert map_size(expected) == 6
    assert rows(query(token, "crm.page_companies", %{page_size: 1, sort: "domain"})) == [expected]

    assert ids(token, %{}) == [b, a, c]

    for sort <- ~w(domain owner added) do
      assert ids(token, %{sort: sort}) == [a, b, c]

      assert ids(token, %{sort: sort, dir: "desc"}) ==
               if(sort == "added", do: [c, b, a], else: [b, a, c])
    end

    assert ids(token, %{q: "example"}) == []
    assert ids(token, %{filter: Jason.encode!(leaf("domain_name", "contains", "/PATH"))}) == [b]
    assert ids(token, %{filter: Jason.encode!(leaf("account_owner_id", "eq", "Ben"))}) == [b]
    assert ids(token, %{filter: unknown("account_owner_id")}) == [c]

    accepted(
      command(token, "crm.assign_account_owner", %{company_id: a, account_owner_id: "Zoe"})
    )

    assert ids(token, %{sort: "owner"}) == [b, a, c]
  end

  test "money and literal text filters agree with fixtures before paging", %{token: token} do
    amounts = [
      money("EUR", 0),
      money("USD", 1),
      money("EUR", 2),
      nil,
      money("EUR", -1),
      money("EUR", 9_007_199_254_740_993)
    ]

    fixtures =
      for {amount, n} <- Enum.with_index(amounts) do
        name = "Ó%_\\#{n}"
        id = add(token, %{name: name, annual_revenue: amount})
        %{"company_id" => id, "name" => name, "annual_revenue" => amount}
      end

    add(token, %{name: "Óther"})
    catalogue = %{company: %{"annual_revenue" => :money, "name" => :text}}
    term = "ó%_\\"

    for condition <- [
          %{"field" => "annual_revenue", "op" => "unknown"},
          leaf("annual_revenue", "eq", money("EUR", 0)),
          leaf("annual_revenue", "lte", money("EUR", 2)),
          leaf("annual_revenue", "gt", money("EUR", 9_007_199_254_740_992))
        ] do
      tree = %{"and" => [leaf("name", "contains", term), condition]}
      {:ok, matches} = Crm.DirectoryFilters.compile(:company, tree, catalogue)
      expected = for row <- fixtures, matches.(row), do: row["company_id"]
      assert ids(token, %{filter: Jason.encode!(tree)}) == expected
    end

    assert ids(token, %{q: term}) == Enum.map(fixtures, & &1["company_id"])
    ref = observe()
    filter = Jason.encode!(leaf("annual_revenue", "gte", money("EUR", 0)))

    assert ids(token, %{q: term, filter: filter, page: 2, page_size: 1}) == [
             Enum.at(fixtures, 2)["company_id"]
           ]

    assert_received {^ref, sql, 1}
    assert sql =~ ~r/WHERE .*strpos.*ORDER BY .*LIMIT .*OFFSET /
    refute sql =~ "ó%"
    refute_received {^ref, _, _}
  end

  test "trash, restoration and destruction change the next page", %{token: token} do
    a = add(token, %{name: "A"})
    b = add(token, %{name: "B"})
    accepted(command(token, "crm.delete_company", %{company_id: a}))
    assert ids(token, %{page_size: 1}) == [b]
    assert ids(token, %{in_trash: true}) == [a]
    accepted(command(token, "crm.restore_company", %{company_id: a}))
    assert ids(token, %{}) == [a, b]
    accepted(command(token, "crm.delete_company", %{company_id: a}))
    accepted(command(token, "crm.destroy_company", %{company_id: a}))
    assert ids(token, %{in_trash: true}) == []
    assert ids(token, %{q: "A"}) == []
  end

  test "search and filter operands stay out of request and SQL logs", %{token: token} do
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    args = %{
      q: "private-search-marker",
      filter: Jason.encode!(leaf("name", "eq", "private-name-marker"))
    }

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        conn = query(token, "crm.page_companies", args)
        assert conn.status == 200 and conn.query_string == ""
        denied = get(build_conn(), "/api/queries/crm.page_companies", args)
        assert denied.status == 401 and denied.query_string == ""
      end)

    assert log =~ "GET /api/queries/crm.page_companies"
    assert log =~ "ehos_contract_auth_decisions"
    refute log =~ "private-search-marker"
    refute log =~ "private-name-marker"
  end

  defp restricted(grants, grant),
    do: [
      Testing.credential("ben", grants -- [grant]),
      Testing.credential("ben", grants, %{grant => %{"company_id" => ["one"]}}),
      Testing.credential("ben", grants, %{grant => %{}})
    ]

  defp observe do
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.observe/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    ref
  end

  @spec observe(list(), map(), map(), {pid(), reference()}) :: :ok
  def observe(_, _, %{query: query, result: {:ok, %{num_rows: count}}}, {pid, ref})
      when pid == self() do
    if query =~ ~r/FROM "companies"/, do: send(pid, {ref, query, count})
    :ok
  end

  def observe(_, _, _, _), do: :ok

  defp money(code, amount), do: %{"currency_code" => code, "amount_micros" => amount}
  defp leaf(field, op, value), do: %{"field" => field, "op" => op, "value" => value}
  defp unknown(field), do: Jason.encode!(%{"field" => field, "op" => "unknown"})
  defp add(token, params), do: create(token, "crm.add_company", params, "company_id")

  defp ids(token, params),
    do: Enum.map(rows(query(token, "crm.page_companies", params)), & &1["company_id"])
end
