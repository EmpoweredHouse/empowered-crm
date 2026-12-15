defmodule CrmWeb.CompanyTotalsTest do
  use CrmWeb.ApiCase
  alias Crm.DeclarationFixtures, as: Fixtures
  @directory "crm.company_directory_totals"
  @abv "crm.company_abv_totals"
  @base ~w(crm.page_companies crm.list_companies crm.find_company)
  @sources ~w(crm.find_company_abv crm.list_opportunities crm.find_opportunity crm.list_metrics crm.find_metric crm.find_booking crm.find_booking_day_benchmark crm.find_reporting_currency)

  @now ~U[2025-12-30 16:00:00.000000Z]
  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject><gesmes:Sender><gesmes:name>European Central Bank</gesmes:name></gesmes:Sender>
  <Cube><Cube time='2025-12-30'>
  <Cube currency='USD' rate='1.25'/>
  <Cube currency='PLN' rate='4.3000'/>
  </Cube></Cube></gesmes:Envelope>
  """
  test "independent minimal grants distinguish empty selections from denied or invalid reads" do
    Fixtures.requests("find_company_abv", member("writer"))

    for {name, grants} <- [{@directory, [@directory | @base]}, {@abv, [@abv | @base ++ @sources]}] do
      token = credential("reader", grants)

      assert [%{"company_count" => 0, "dimension" => "footer"} = footer] =
               rows(query(token, name, %{q: "no such business"}))

      if name == @abv, do: assert(footer["state"] == "unknown")
      assert [] == rows(query(token, name, %{filter: "{"}))

      for grant <- grants do
        assert query(credential("reader", grants -- [grant]), name, %{}).status == 403
      end

      for invalid <- [
            credential("reader", grants, %{}, act: %{"sub" => "agent"}),
            credential("reader", grants, %{name => %{"company_id" => ["limited"]}}),
            credential("admin", ["crm.edit_company", "crm.define_metric" | grants -- [name]])
          ] do
        assert query(invalid, name, %{}).status == 403
      end

      assert query(token, name, %{page: 2}).status == 422

      assert build_conn()
             |> put_req_header("authorization", "Bearer " <> token)
             |> get("/api/queries/#{name}?q=a&q=b")
             |> Map.fetch!(:status) == 422
    end
  end

  test "the filtered owner groups and footer reconcile across pages without writing events" do
    t = member("reader")

    for n <- 1..27 do
      money =
        if n < 27, do: %{amount_micros: n - 1, currency_code: if(n == 1, do: "USD", else: "EUR")}

      create(
        t,
        "crm.add_company",
        %{name: "Match #{n}", annual_revenue: money, account_owner_id: if(n <= 20, do: "one")},
        "company_id"
      )
    end

    create(t, "crm.add_company", %{name: "Other"}, "company_id")
    before = count()
    pages = for n <- 1..2, do: rows(query(t, "crm.page_companies", %{q: "match", page: n}))
    assert Enum.map(pages, &length/1) == [25, 2]
    [footer, unassigned, owner] = rows(query(t, @directory, %{q: "match", group_by: "owner"}))
    assert footer["company_count"] == 27
    assert footer["known_revenue_count"] == 26 and footer["unknown_revenue_count"] == 1

    assert footer["revenue_by_currency"] == [
             %{"currency_code" => "EUR", "amount_micros" => 325},
             %{"currency_code" => "USD", "amount_micros" => 0}
           ]

    assert owner["account_owner_id"] == "one" and owner["company_count"] == 20
    assert unassigned["account_owner_id"] == nil and unassigned["company_count"] == 7
    assert count() == before
  end

  test "confirmed lines, correction, reassignment, withdrawal and proven erasure" do
    t = member("writer")
    Fixtures.requests("find_company_abv", t)
    a = Fixtures.requests("confirm_booking", t).success
    accepted(command(t, "crm.edit_company", %{company_id: a.company_id, name: "Example"}))
    p = change(%{a | expected_company_version: 2}, %{"currency_code" => "EUR"})

    offer =
      create(
        t,
        "crm.create_opportunity",
        %{
          company_id: p.company_id,
          amount: %{currency_code: "USD", amount_micros: 10_000_000_000}
        },
        "opportunity_id"
      )

    usd =
      change(%{p | booking_id: "second", opportunity_id: offer}, %{
        "currency_code" => "USD",
        "amount_micros" => 10_000_000_000,
        "months" => 1
      })

    accepted(command(t, "crm.confirm_booking", p))

    assert %{
             "state" => "incomplete",
             "total_micros" => nil,
             "source_by_currency" => [%{"amount_micros" => 80_000_000_000}]
           } = example(t)

    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(@xml, @now)
    assert example(t)["total_micros"] == 344_000_000_000
    accepted(command(t, "crm.confirm_booking", usd))

    assert %{
             "total_micros" => 378_400_000_000,
             "publication_date" => "2025-12-30",
             "source_by_currency" => [%{"currency_code" => "EUR"}, %{"currency_code" => "USD"}]
           } = example(t)

    accepted(
      command(t, "crm.assign_account_owner", %{
        company_id: p.company_id,
        account_owner_id: "second"
      })
    )

    corrected =
      change(%{p | expected_company_version: 3, expected_revision: 1}, %{"months" => 3})
      |> Map.merge(%{
        expected_prior_company_version: 3,
        expected_prior_opportunity_version: 1,
        reason: "terms"
      })

    accepted(command(t, "crm.correct_booking", corrected))

    assert [
             %{"total_micros" => 292_400_000_000},
             %{"account_owner_id" => "second", "total_micros" => 292_400_000_000}
           ] = rows(query(t, @abv, %{q: "Example", group_by: "owner"}))

    withdrawal =
      Map.drop(%{p | expected_revision: 2, expected_company_version: 3}, [
        :effective_date,
        :lines_json
      ])
      |> Map.put(:reason, "cancelled")

    accepted(command(t, "crm.withdraw_booking", withdrawal))
    assert example(t)["total_micros"] == 34_400_000_000
    accepted(command(t, "crm.delete_opportunity", %{opportunity_id: offer}))
    assert rows(query(t, @abv, %{q: "Example"})) == []
    accepted(command(t, "crm.restore_opportunity", %{opportunity_id: offer}))
    assert example(t)["total_micros"] == 34_400_000_000

    for op <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{op}_opportunity", %{opportunity_id: offer}))

    assert %{
             "incomplete_count" => 1,
             "source_incomplete" => true,
             "source_by_currency" => [],
             "total_micros" => nil
           } = example(t)

    assert rows(query(t, @abv, %{in_trash: true})) == []
  end

  test "an inaccessible field inside OR or missing grouping authority suppresses every count" do
    t = member("reader")
    Fixtures.requests("find_company_abv", t)
    Fixtures.requests("list_company_qualifications", t)

    for {name, grants} <- [{@directory, [@directory | @base]}, {@abv, [@abv | @base ++ @sources]}] do
      reader = credential("reader", grants)
      no_tree = credential("reader", ["crm.list_company_qualifications" | grants])
      assert [] == rows(query(reader, name, %{group_by: "icp"}))
      assert [] == rows(query(no_tree, name, %{group_by: "industry_id"}))

      assert [] ==
               rows(
                 query(reader, name, %{
                   filter:
                     Jason.encode!(%{
                       or: [
                         %{field: "name", op: "unknown"},
                         %{field: "icp", op: "eq", value: false}
                       ]
                     })
                 })
               )

      assert [
               %{"company_count" => 3},
               %{"icp" => false, "company_count" => 1},
               %{"icp" => nil, "company_count" => 2}
             ] = rows(query(no_tree, name, %{group_by: "icp"}))
    end
  end

  test "an active parent includes an archived child once but direct archived criteria pause" do
    t = member("reader")
    Fixtures.requests("find_company_abv", t)
    parent = node(t, 0, "Industry", nil)
    child = node(t, 1, "Child", parent)
    company = create(t, "crm.add_company", %{name: "Child"}, "company_id")

    accepted(
      command(t, "crm.set_company_industry", %{
        company_id: company,
        expected_revision: 0,
        expected_lifecycle_revision: 0,
        expected_tree_version: 2,
        industry_id: child
      })
    )

    action = %{tree_id: "directory", expected_version: 2, industry_id: child}
    accepted(command(t, "crm.archive_industry", action))

    by = fn id ->
      %{
        group_by: "industry_id",
        filter: Jason.encode!(%{field: "industry_id", op: "eq", value: id})
      }
    end

    for name <- [@directory, @abv] do
      assert [%{"company_count" => 1}, %{"industry_id" => ^child, "company_count" => 1}] =
               rows(query(t, name, by.(parent)))

      assert [] == rows(query(t, name, by.(child)))
    end

    accepted(command(t, "crm.restore_industry", %{action | expected_version: 3}))
    assert [_, %{"industry_id" => ^child}] = rows(query(t, @directory, by.(child)))
  end

  test "missing FX retains all native lines but only fully known companies enter a subtotal" do
    t = member("reader")
    policy = Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    accepted(command(t, "crm.confirm_booking", change(p, %{"currency_code" => "USD"})))
    accepted(command(t, "crm.confirm_booking", %{p | booking_id: "domestic"}))
    zero = Fixtures.requests("confirm_booking", t).success
    accepted(command(t, "crm.confirm_booking", change(zero, %{"amount_micros" => 0})))
    create(t, "crm.add_company", %{name: "No orders"}, "company_id")
    ids = [policy.success.company_id, p.company_id, zero.company_id]

    filter =
      Jason.encode!(%{
        or:
          Enum.map(ids, &%{field: "company_id", op: "eq", value: &1}) ++
            [%{field: "name", op: "eq", value: "No orders"}]
      })

    n = count()

    assert [
             %{
               "state" => "incomplete",
               "known_count" => 2,
               "unknown_count" => 1,
               "incomplete_count" => 1,
               "source_incomplete" => false,
               "known_subtotal_micros" => 80_000_000_000,
               "total_micros" => nil,
               "source_by_currency" => [
                 %{"amount_micros" => 160_000_000_000, "currency_code" => "PLN"},
                 %{"currency_code" => "USD", "amount_micros" => 80_000_000_000}
               ]
             }
           ] = rows(query(t, @abv, %{filter: filter}))

    assert count() == n
    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(@xml, @now)

    assert [
             %{
               "state" => "incomplete",
               "known_count" => 3,
               "known_subtotal_micros" => 435_200_000_000,
               "total_micros" => nil
             }
           ] = rows(query(t, @abv, %{filter: filter}))
  end

  test "annual revenue overflow withholds only the affected currency" do
    t = member("reader")

    for {code, n} <- [{"EUR", 9_223_372_036_854_775_807}, {"EUR", 1}, {"USD", 12}] do
      create(
        t,
        "crm.add_company",
        %{annual_revenue: %{currency_code: code, amount_micros: n}},
        "company_id"
      )
    end

    assert [
             %{
               "overflow_currencies" => ["EUR"],
               "revenue_by_currency" => [%{"currency_code" => "USD", "amount_micros" => 12}]
             }
           ] = rows(query(t, @directory, %{}))
  end

  test "round each line to even before adding, then withhold an overflowing sum" do
    t = member("reader")
    Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    accepted(command(t, "crm.edit_company", %{company_id: p.company_id, name: "Example"}))
    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(@xml, @now)

    for id <- ["one", "two"] do
      line =
        change(%{p | expected_company_version: 2, booking_id: id}, %{
          "amount_micros" => 5,
          "months" => 1,
          "currency_code" => "EUR"
        })

      accepted(command(t, "crm.confirm_booking", line))
    end

    assert %{"total_micros" => 44, "source_by_currency" => [%{"amount_micros" => 10}]} =
             example(t)

    max =
      change(%{p | expected_company_version: 2}, %{
        "months" => 1,
        "amount_micros" => 9_223_372_036_854_775_807
      })

    accepted(command(t, "crm.confirm_booking", max))

    assert %{
             "total_micros" => nil,
             "state" => "incomplete",
             "incomplete_count" => 1,
             "source_incomplete" => false
           } = example(t)

    accepted(command(t, "crm.confirm_booking", %{max | booking_id: "overflow"}))

    assert %{
             "total_micros" => nil,
             "source_incomplete" => true,
             "source_by_currency" => [%{"currency_code" => "EUR"}]
           } = example(t)
  end

  test "an enabled table cell with average aggregation cannot authorize an ABV sum" do
    t = member("reader")
    id = Ecto.UUID.generate()

    definition = %{
      key: "abv",
      name: "Bookings",
      abbreviation: "ABV",
      meaning: "Confirmed orders",
      record_kind: "company",
      output_type: "money",
      mode: "manual",
      read_scope: "explicit_grants",
      aggregation: "average",
      surfaces: ["table"]
    }

    accepted(command(t, "crm.define_metric", %{metric_id: id, definition: definition}))

    accepted(
      command(t, "crm.activate_manual_metric", %{
        metric_id: id,
        expected_revision: 1,
        version: 1,
        effective_date: "2026-12-01",
        confirmed: true
      })
    )

    accepted(
      command(t, "crm.set_metric_enabled", %{metric_id: id, expected_revision: 2, enabled: true})
    )

    cid = create(t, "crm.add_company", %{}, "company_id")

    assert %{"state" => "unknown"} =
             row(query(t, "crm.find_company_abv", %{company_id: cid, surface: "table"}))

    assert [] == rows(query(t, @abv, %{}))
    assert [%{"company_count" => 1}] = rows(query(t, @directory, %{}))
  end

  test "metric suspension hides all coverage, reactivation restores it" do
    t = member("reader")
    id = Fixtures.requests("find_company_abv", t).expected["metric_id"]
    assert [%{"known_count" => 1}] = rows(query(t, @abv, %{}))

    accepted(
      command(t, "crm.set_metric_enabled", %{metric_id: id, expected_revision: 3, enabled: false})
    )

    assert [] == rows(query(t, @abv, %{}))

    accepted(
      command(t, "crm.set_metric_enabled", %{metric_id: id, expected_revision: 4, enabled: true})
    )

    assert [%{"known_count" => 1}] = rows(query(t, @abv, %{}))
  end

  defp change(p, changes) do
    line = hd(Jason.decode!(p.lines_json)["lines"])
    %{p | lines_json: Jason.encode!(%{format: 1, lines: [Map.merge(line, changes)]})}
  end

  defp example(t), do: hd(rows(query(t, @abv, %{q: "Example"})))
  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)

  defp node(t, v, name, parent) do
    accepted(
      command(t, "crm.add_industry", %{
        name: name,
        tree_id: "directory",
        expected_version: v,
        parent_id: parent
      })
    )

    hd(row(query(t, "crm.get_industry_tree", %{}))["industries"])["industry_id"]
  end
end
