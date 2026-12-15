defmodule CrmWeb.ExplanationsTest do
  use CrmWeb.ApiCase
  alias Crm.DeclarationFixtures, as: Fixtures
  @abv "crm.explain_company_abv"
  @formula "crm.explain_company_metric"
  @now ~U[2028-02-29 12:00:00.000000Z]
  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject><gesmes:Sender><gesmes:name>European Central Bank</gesmes:name></gesmes:Sender>
  <Cube><Cube time='2025-12-30'>
  <Cube currency='USD' rate='1.25'/>
  <Cube currency='PLN' rate='4.3000'/>
  </Cube></Cube></gesmes:Envelope>
  """
  setup do
    mock_runtime(@now, 1, [1])
    t = member("reader")
    %{token: t}
  end

  test "confirmed orders replay without appending and refuse ambiguous parameters", %{token: t} do
    p = Fixtures.requests("find_company_abv", t).success
    n = count()

    assert %{"total_micros" => 80_000_000_000, "reference" => ref} =
             result = row(query(t, @abv, p))

    replay = Map.put(p, :reference, ref)

    logs =
      ExUnit.CaptureLog.capture_log(fn ->
        conn = query(t, @abv, replay)
        assert conn.query_string == ""
        assert row(conn) == result
      end)

    refute logs =~ ref
    refute logs =~ p.company_id
    assert row(query(member("another"), @abv, replay)) == nil

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> t)
      |> get(
        "/api/queries/" <> @abv <> "?surface=table&surface=detail&company_id=" <> p.company_id
      )

    assert conn.status == 422
    assert count() == n
  end

  test "native formula keeps its original revision after an edit", %{token: t} do
    draft = Fixtures.requests("save_metric_formula", nil).success
    accepted(command(t, "crm.save_metric_formula", draft))
    [field] = Crm.Metrics.Package.ids(draft.formula_json)

    accepted(
      command(t, "crm.activate_metric_formula", %{
        metric_id: draft.metric_id,
        version: 1,
        expected_revision: 2,
        confirmed: true,
        effective_date: "2026-12-01",
        review_digest: Crm.Metrics.Package.digest(draft.formula_json)
      })
    )

    accepted(
      command(t, "crm.set_metric_enabled", %{
        metric_id: draft.metric_id,
        expected_revision: 3,
        enabled: true
      })
    )

    id = create(t, "crm.add_company", %{}, "company_id")
    p = %{company_id: id, metric_id: draft.metric_id, surface: "detail"}

    set = fn n, r ->
      accepted(
        command(t, "crm.set_company_custom_value", %{
          company_id: id,
          field_id: field,
          expected_field_version: 1,
          expected_lifecycle_revision: 0,
          expected_revision: r,
          value_json: Jason.encode!(%{type: "number", value: n})
        })
      )
    end

    set.(3, 0)

    assert %{"unit" => "EUR", "value" => "60000000000", "reference" => ref} =
             result = row(query(t, @formula, p))

    set.(4, 1)
    assert %{"value" => "80000000000"} = row(query(t, @formula, p))

    accepted(
      command(t, "crm.clear_company_custom_value", %{
        company_id: id,
        field_id: field,
        expected_field_version: 1,
        expected_lifecycle_revision: 0,
        expected_revision: 2
      })
    )

    assert %{"state" => "unknown", "value" => nil} = row(query(t, @formula, p))
    assert row(query(t, @formula, Map.put(p, :reference, ref))) == result
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_company_custom_values)
    assert EhosContract.erase(:company_custom_values, id, actor: actor) == {:ok, :erased}
    assert row(query(t, @formula, Map.put(p, :reference, ref))) == nil
  end

  test "old keys decrypt until calendar expiry or emergency revocation", %{token: t} do
    p = Fixtures.requests("find_company_abv", t).success
    first = row(query(t, @abv, p))
    assert "1.k1." <> _ = first["reference"]
    expiry = ~U[2029-02-28 12:00:00.000000Z]
    assert first["expires_at"] == DateTime.to_iso8601(expiry)
    replay = Map.put(p, :reference, first["reference"])
    mock_runtime(DateTime.add(expiry, -1, :microsecond), 2, [2, 1])
    assert row(query(t, @abv, replay)) == first
    second = row(query(t, @abv, p))
    assert "1.k2." <> _ = second["reference"]
    mock_runtime(expiry, 2, [2, 1])
    assert row(query(t, @abv, replay)) == nil
    mock_runtime(DateTime.add(expiry, -1, :microsecond), 2, [2])
    assert row(query(t, @abv, replay)) == nil
    assert row(query(t, @abv, %{replay | reference: second["reference"]})) == second
    mock_runtime(@now, 1, [1], installation: "other")
    assert row(query(t, @abv, replay)) == nil
    mock_runtime(@now, 1, [1], redacted: false)
    assert row(query(t, @abv, p)) == nil
    mock_runtime(@now, 1, [])
    assert row(query(t, @abv, p)) == nil
    assert %{"state" => "known"} = row(query(t, "crm.find_company_abv", p))
  end

  test "the explanation is independent of totals and requires all direct reads", %{token: t} do
    p = Fixtures.requests("find_company_abv", t).success

    grants =
      ~w(crm.explain_company_abv crm.find_company_abv crm.list_companies crm.find_company crm.list_opportunities crm.find_opportunity crm.list_metrics crm.find_metric crm.find_booking crm.find_booking_day_benchmark crm.find_reporting_currency)

    n = count()
    assert %{"reference" => ref} = row(query(credential("reader", grants), @abv, p))

    for absent <- grants do
      conn = query(credential("reader", grants -- [absent]), @abv, p)
      assert conn.status == 403
      refute conn.resp_body =~ ref
      scoped = credential("reader", grants, %{absent => %{"company_id" => ["limited"]}})
      assert query(scoped, @abv, p).status == 403
    end

    assert query(credential("reader", grants, %{}, act: %{"sub" => "agent"}), @abv, p).status ==
             403

    assert row(query(t, @abv, Map.put(p, :reference, ref <> "A"))) == nil
    assert query(t, @abv, Map.put(p, :filter, "x")).status == 422
    assert count() == n
  end

  test "a shared column is checked on table and linked preview including revision", %{token: t} do
    f = Fixtures.requests("find_company_abv", t)

    json =
      Jason.encode!(%{
        "version" => 1,
        "columns" => ["name", "metric:" <> f.expected["metric_id"]],
        "sort" => "name",
        "dir" => "asc",
        "filter" => nil
      })

    id =
      create(
        t,
        "crm.publish_workspace_view",
        %{kind: "company", definition: json},
        "workspace_view_id"
      )

    p = Map.merge(f.success, %{surface: "table", view_id: id})
    assert row(query(t, @abv, Map.delete(p, :view_id))) == nil
    assert %{"reference" => ref} = row(query(t, @abv, p))
    assert %{"reference" => _} = row(query(t, @abv, %{p | surface: "detail"}))
    assert row(query(t, @abv, Map.merge(p, %{surface: "detail", reference: ref}))) == nil

    accepted(
      command(t, "crm.revise_workspace_view", %{
        workspace_view_id: id,
        expected_revision: 1,
        definition: json
      })
    )

    assert row(query(t, @abv, Map.put(p, :reference, ref))) == nil

    accepted(
      command(t, "crm.withdraw_workspace_view", %{workspace_view_id: id, expected_revision: 2})
    )

    assert row(query(t, @abv, p)) == nil
  end

  test "same-date FX corrections and setting changes retain exact observation identity", %{
    token: t
  } do
    Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    [line] = Jason.decode!(p.lines_json)["lines"]
    line = %{line | "currency_code" => "EUR", "months" => 3}

    accepted(
      command(t, "crm.confirm_booking", %{
        p
        | lines_json: Jason.encode!(%{format: 1, lines: [line]})
      })
    )

    q = %{company_id: p.company_id, surface: "detail"}
    assert %{"state" => "incomplete", "total_micros" => nil} = row(query(t, @abv, q))

    [first, middle, last] =
      results =
      for {rate, i, total} <- [
            {"4.3000", 0, 258_000_000_000},
            {"4.2000", 1, 252_000_000_000},
            {"4.3000", 2, 258_000_000_000}
          ] do
        assert {:ok, :recorded} =
                 Crm.Reporting.Import.ingest(
                   String.replace(@xml, "4.3000", rate),
                   DateTime.add(~U[2025-12-30 16:00:00.000000Z], i)
                 )

        assert %{"total_micros" => ^total, "delayed" => true} = result = row(query(t, @abv, q))
        result
      end

    assert first["digest"] == last["digest"]
    assert length(Enum.uniq_by(results, & &1["observation_id"])) == 3

    assert hd(Jason.decode!(last["lines_json"])["lines"])["corrects_id"] ==
             middle["observation_id"]

    worker = Oban.Worker.to_string(Crm.Reporting.Refresh)

    job =
      Crm.Repo.insert!(%Oban.Job{
        worker: worker,
        args: %{},
        state: "retryable",
        attempted_at: @now
      })

    assert %{"refresh_failed" => true} = failed = row(query(t, @abv, q))
    Crm.Repo.delete!(job)
    assert row(query(t, @abv, Map.put(q, :reference, failed["reference"]))) == failed

    for {code, n} <- [{"EUR", 1}, {"PLN", 2}],
        do:
          accepted(
            command(t, "crm.set_reporting_currency", %{
              reporting_id: "organization",
              expected_revision: n,
              currency_code: code
            })
          )

    for r <- results, do: assert(row(query(t, @abv, Map.put(q, :reference, r["reference"]))) == r)
  end

  test "the two directory pages reconcile with native amounts and the known subtotal before and after FX",
       %{token: t} do
    f = Fixtures.requests("find_company_abv", t)
    mixed = Fixtures.requests("confirm_booking", t).success
    zero = Fixtures.requests("confirm_booking", t).success

    for {order, changes} <- [
          {mixed, %{"currency_code" => "USD"}},
          {%{mixed | booking_id: "domestic"}, %{}},
          {zero, %{"amount_micros" => 0}}
        ] do
      [line] = Jason.decode!(order.lines_json)["lines"]
      json = Jason.encode!(%{format: 1, lines: [Map.merge(line, changes)]})
      accepted(command(t, "crm.confirm_booking", %{order | lines_json: json}))
    end

    empty = create(t, "crm.add_company", %{name: "No orders"}, "company_id")
    ids = [f.success.company_id, mixed.company_id, zero.company_id, empty]
    filter = Jason.encode!(%{or: Enum.map(ids, &%{field: "company_id", op: "eq", value: &1})})

    definition =
      Jason.encode!(%{
        "version" => 1,
        "columns" => ["name", "metric:" <> f.expected["metric_id"]],
        "sort" => "name",
        "dir" => "asc",
        "filter" => nil
      })

    view =
      create(
        t,
        "crm.publish_workspace_view",
        %{kind: "company", definition: definition},
        "workspace_view_id"
      )

    for {known, subtotal} <- [{2, 80_000_000_000}, {3, 435_200_000_000}] do
      if known == 3 do
        assert {:ok, :recorded} =
                 Crm.Reporting.Import.ingest(@xml, ~U[2025-12-30 16:00:00.000000Z])
      end

      before = count()

      pages =
        for page <- 1..2,
            do: rows(query(t, "crm.page_companies", %{filter: filter, page: page, page_size: 2}))

      assert Enum.map(pages, &length/1) == [2, 2]
      companies = for page <- pages, c <- page, do: c["company_id"]
      assert Enum.sort(companies) == Enum.sort(ids)

      results =
        for id <- companies,
            do: row(query(t, @abv, %{company_id: id, surface: "table", view_id: view}))

      [footer | groups] =
        rows(query(t, "crm.company_abv_totals", %{filter: filter, group_by: "owner"}))

      assert %{
               "known_count" => ^known,
               "known_subtotal_micros" => ^subtotal,
               "unknown_count" => 1,
               "total_micros" => nil
             } = footer

      assert Enum.sum(Enum.map(groups, & &1["company_count"])) == 4
      assert Enum.sum(Enum.map(groups, &(&1["known_subtotal_micros"] || 0))) == subtotal
      assert Enum.count(results, &(&1["state"] == "known")) == known
      assert Enum.sum(Enum.map(results, &(&1["total_micros"] || 0))) == subtotal

      native =
        for result <- results,
            line <- Jason.decode!(result["lines_json"])["lines"],
            reduce: %{} do
          sums ->
            Map.update(
              sums,
              line["currency_code"],
              line["amount_micros"],
              &(&1 + line["amount_micros"])
            )
        end

      assert native == %{"PLN" => 160_000_000_000, "USD" => 80_000_000_000}

      assert native ==
               Map.new(footer["source_by_currency"], &{&1["currency_code"], &1["amount_micros"]})

      assert count() == before
    end
  end

  test "pagination binds the complete membership to one reference", %{token: t} do
    Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    [line] = Jason.decode!(p.lines_json)["lines"]
    lines = for i <- 1..100, do: %{line | "line_id" => to_string(i)}

    accepted(
      command(t, "crm.confirm_booking", %{
        p
        | booking_id: "a",
          lines_json: Jason.encode!(%{format: 1, lines: lines})
      })
    )

    accepted(command(t, "crm.confirm_booking", %{p | booking_id: "b"}))
    q = %{company_id: p.company_id, surface: "detail"}

    assert %{"next_cursor" => cursor, "reference" => ref, "total_micros" => total} =
             first = row(query(t, @abv, q))

    assert length(Jason.decode!(first["lines_json"])["lines"]) == 100
    next = Map.merge(q, %{cursor: cursor, reference: ref})
    other = row(query(t, @abv, q))
    assert row(query(t, @abv, %{next | reference: other["reference"]})) == nil

    withdrawal =
      p
      |> Map.drop([:effective_date, :lines_json])
      |> Map.merge(%{booking_id: "b", expected_revision: 1, reason: "cancelled"})

    accepted(command(t, "crm.withdraw_booking", withdrawal))

    assert %{"next_cursor" => nil, "reference" => ^ref, "total_micros" => ^total} =
             page = row(query(t, @abv, next))

    assert [%{"booking_id" => "b"}] = Jason.decode!(page["lines_json"])["lines"]
    assert row(query(t, @abv, q))["next_cursor"] == nil
  end

  test "opportunity inputs include inactive dependencies but disclose only executed values", %{
    token: t
  } do
    action = "crm.explain_opportunity_metric"
    id = create(t, "crm.create_opportunity", %{}, "opportunity_id")
    flag = field(t, "boolean", "choose")
    amount = field(t, "number", "amount_input")

    definition = %{
      key: "scenario",
      name: "Scenario",
      abbreviation: "SCN",
      meaning: "Scenario output",
      record_kind: "opportunity",
      output_type: "number",
      mode: "formula",
      read_scope: "explicit_grants",
      aggregation: "none",
      surfaces: ["detail"]
    }

    metric =
      create(
        t,
        "crm.define_metric",
        %{metric_id: Ecto.UUID.generate(), definition: definition},
        "metric_id"
      )

    bindings = %{
      choose: %{unit: "boolean", version: 1, field_id: flag},
      amount: %{unit: "ratio", version: 1, field_id: amount}
    }

    root = %{
      op: "if",
      args: [
        %{ref: "choose"},
        %{op: "/", args: [%{unit: "ratio", value: "1"}, %{ref: "amount"}]},
        %{unit: "ratio", value: "0"}
      ]
    }

    package = %{
      format: "v1",
      evaluator: 1,
      expression_version: 1,
      unit: "ratio",
      bindings: bindings,
      parameters: %{},
      expression: Jason.encode!(%{format: "v1", root: root}),
      cases: [%{date: "2026-03-01", inputs: %{choose: true, amount: "2"}, expected: "0.5"}]
    }

    activate(t, metric, package, 1, 1)

    accepted(
      command(t, "crm.set_metric_enabled", %{
        metric_id: metric,
        expected_revision: 3,
        enabled: true
      })
    )

    q = %{opportunity_id: id, metric_id: metric, surface: "detail"}
    assert %{"state" => "unknown", "value" => nil} = row(query(t, action, q))

    set = fn f, type, value, n ->
      accepted(
        command(t, "crm.set_opportunity_custom_value", %{
          opportunity_id: id,
          field_id: f,
          expected_field_version: 1,
          expected_lifecycle_revision: 0,
          expected_revision: n,
          value_json: Jason.encode!(%{type: type, value: value})
        })
      )
    end

    set.(flag, "boolean", false, 0)
    set.(amount, "number", 932_711, 0)

    grants =
      ~w(crm.explain_opportunity_metric crm.list_metrics crm.find_metric crm.list_opportunities crm.find_opportunity crm.find_custom_field crm.list_opportunity_custom_values)

    reader = credential("reader", grants)
    assert %{"value" => "0", "reference" => ref} = first = row(query(reader, action, q))
    refute first["inputs_json"] =~ "932711"
    refute first["steps_json"] =~ "932711"
    replay = Map.put(q, :reference, ref)
    assert query(reader, action, replay).status == 403

    for g <- grants,
        do: assert(query(credential("reader", grants -- [g]), action, q).status == 403)

    set.(flag, "boolean", true, 1)
    set.(amount, "number", 0, 1)
    assert %{"state" => "calculation_error", "value" => nil} = row(query(t, action, q))

    accepted(
      command(t, "crm.revise_metric", %{
        metric_id: metric,
        definition: definition,
        expected_revision: 4
      })
    )

    assert %{"metric_version" => 1, "metric_revision" => 5} = row(query(t, action, q))
    replacement = field(t, "number", "replacement")

    package2 = %{
      package
      | bindings: %{new: %{unit: "ratio", version: 1, field_id: replacement}},
        expression_version: 2,
        expression: Jason.encode!(%{format: "v1", root: %{ref: "new"}}),
        cases: [%{date: "2026-03-01", inputs: %{new: "4"}, expected: "4"}]
    }

    activate(t, metric, package2, 2, 5)
    set.(replacement, "number", 7, 0)
    assert %{"value" => "7", "metric_version" => 2} = row(query(t, action, q))
    assert row(query(t, action, replay)) == first
    accepted(command(t, "crm.archive_custom_field", %{field_id: amount, expected_version: 1}))
    assert row(query(t, action, replay)) == nil
    assert %{"value" => "7"} = row(query(t, action, q))
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_opportunity_custom_values)
    assert EhosContract.erase(:opportunity_custom_values, id, actor: actor) == {:ok, :erased}
    assert row(query(t, action, q)) == nil
  end

  test "a transferred order is counted once per cut and destruction prevents replay", %{token: t} do
    Fixtures.requests("find_company_abv", t)
    a = Fixtures.requests("confirm_booking", t).success
    b = %{Fixtures.requests("confirm_booking", t).success | booking_id: a.booking_id}
    accepted(command(t, "crm.confirm_booking", a))
    qa = %{company_id: a.company_id, surface: "detail"}
    qb = %{qa | company_id: b.company_id}
    first = row(query(t, @abv, qa))
    old = Map.put(qa, :reference, first["reference"])

    accepted(
      command(
        t,
        "crm.correct_booking",
        Map.merge(b, %{
          expected_revision: 1,
          expected_prior_opportunity_version: 1,
          expected_prior_company_version: 1,
          reason: "attribution"
        })
      )
    )

    assert %{"state" => "unknown"} = row(query(t, @abv, qa))
    assert row(query(t, @abv, old)) == first
    assert %{"total_micros" => 80_000_000_000} = second = row(query(t, @abv, qb))

    for action <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{action}_opportunity", %{opportunity_id: a.opportunity_id}))

    assert row(query(t, @abv, old)) == nil
    assert %{failure: 0} = Oban.drain_queue(queue: :events)
    assert row(query(t, @abv, old)) == nil
    assert row(query(t, @abv, Map.put(qb, :reference, second["reference"]))) == second

    for action <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{action}_opportunity", %{opportunity_id: b.opportunity_id}))

    assert row(query(t, @abv, qb)) == nil
    assert row(query(t, @abv, Map.put(qb, :reference, second["reference"]))) == nil
  end

  test "a missing annual plan stays missing after a later correction", %{token: t} do
    Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    [line] = Jason.decode!(p.lines_json)["lines"]

    terms = fn revision ->
      daily =
        Map.merge(line, %{
          "basis" => "daily",
          "kind" => "ta_position",
          "benchmark_revision" => revision,
          "amount_micros" => 850_000_000,
          "months" => 3
        })

      Jason.encode!(%{format: 1, lines: [daily]})
    end

    accepted(command(t, "crm.confirm_booking", %{p | lines_json: terms.(0)}))
    q = %{company_id: p.company_id, surface: "detail"}
    assert %{"state" => "incomplete"} = first = row(query(t, @abv, q))
    plan = Fixtures.requests("set_booking_day_benchmark", t).success
    accepted(command(t, "crm.set_booking_day_benchmark", plan))

    accepted(
      command(
        t,
        "crm.correct_booking",
        Map.merge(p, %{
          lines_json: terms.(1),
          expected_revision: 1,
          expected_prior_opportunity_version: 1,
          expected_prior_company_version: 1,
          reason: "benchmark"
        })
      )
    )

    accepted(
      command(t, "crm.set_booking_day_benchmark", %{plan | annual_days: 228, expected_revision: 1})
    )

    assert %{"total_micros" => 48_237_500_000} = row(query(t, @abv, q))
    assert row(query(t, @abv, Map.put(q, :reference, first["reference"]))) == first
  end

  test "an annual parameter has no trusted start even with a matching calendar year", %{token: t} do
    definition = %{
      key: "annual_days",
      name: "Annual days",
      abbreviation: "AD",
      meaning: "Days per year",
      record_kind: "company",
      output_type: "number",
      mode: "formula",
      read_scope: "explicit_grants",
      aggregation: "none",
      surfaces: ["detail"]
    }

    metric =
      create(
        t,
        "crm.define_metric",
        %{metric_id: Ecto.UUID.generate(), definition: definition},
        "metric_id"
      )

    parameter = %{
      year: 2028,
      version: 1,
      source: "days",
      unit: "day",
      value: "227",
      from: "2028-01-01",
      through: "2028-12-31"
    }

    pkg = %{
      format: "v1",
      evaluator: 1,
      expression_version: 1,
      unit: "day",
      bindings: %{},
      parameters: %{days: parameter},
      expression: Jason.encode!(%{format: "v1", root: %{ref: "days"}}),
      cases: [%{date: "2028-03-01", inputs: %{}, expected: "227"}]
    }

    activate(t, metric, pkg, 1, 1)

    accepted(
      command(t, "crm.set_metric_enabled", %{
        metric_id: metric,
        expected_revision: 3,
        enabled: true
      })
    )

    company = create(t, "crm.add_company", %{}, "company_id")

    assert row(query(t, @formula, %{company_id: company, metric_id: metric, surface: "detail"})) ==
             nil
  end

  test "missing register history withholds the result instead of selecting another head", %{
    token: t
  } do
    p = Fixtures.requests("find_company_abv", t).success
    assert %{"reference" => ref} = row(query(t, @abv, p))
    import Ecto.Query

    {1, _} =
      Crm.Repo.delete_all(from(r in "booking_register", where: r.company_id == ^p.company_id))

    assert row(query(t, @abv, Map.put(p, :reference, ref))) == nil
    assert row(query(t, @abv, p)) == nil
  end

  defp field(t, type, key) do
    create(
      t,
      "crm.define_custom_field",
      %{
        field_id: Ecto.UUID.generate(),
        record_kind: "opportunity",
        field_type: type,
        key: key,
        name: key,
        read_scope: "explicit_grants",
        edit_scope: "explicit_grants",
        constraints: "{}"
      },
      "field_id"
    )
  end

  defp activate(t, metric, pkg, version, revision) do
    bytes = Jason.encode!(pkg)

    accepted(
      command(t, "crm.save_metric_formula", %{
        metric_id: metric,
        version: version,
        expected_revision: revision,
        formula_json: bytes
      })
    )

    accepted(
      command(t, "crm.activate_metric_formula", %{
        metric_id: metric,
        version: version,
        expected_revision: revision + 1,
        confirmed: true,
        effective_date: "2026-12-01",
        review_digest: Crm.Metrics.Package.digest(bytes)
      })
    )
  end

  defp mock_runtime(time, issuer, versions, overrides \\ []) do
    keys =
      Enum.map_join(versions, ",", fn n -> "k#{n}:" <> Base.encode64(:binary.copy(<<n>>, 32)) end)

    opts =
      Keyword.merge(
        [installation: "test", issuer: "k#{issuer}", keys: keys, redacted: true],
        overrides
      )

    Hammox.stub(Crm.Explanations.RuntimeMock, :settings, fn -> {time, opts} end)
  end

  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)
end
