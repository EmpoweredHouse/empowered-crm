defmodule CrmWeb.BookingsApiTest do
  use CrmWeb.ApiCase
  alias Crm.DeclarationFixtures, as: Fixtures

  test "credentialed commands, all named refusals and isolated reads" do
    t = member("orders")

    for action <- ~w(confirm_booking correct_booking withdraw_booking set_booking_day_benchmark) do
      f = Fixtures.requests(action, t)

      for {rule, input} <- f.refusals do
        before = Crm.Repo.aggregate(EhosContract.Event, :count)

        assert json_response(command(t, "crm." <> action, input, Ecto.UUID.generate()), 422) == %{
                 "rejected" => rule
               }

        assert Crm.Repo.aggregate(EhosContract.Event, :count) == before
      end

      accepted(command(t, "crm." <> action, f.success, Ecto.UUID.generate()))
    end

    for name <- ~w(find_booking find_booking_day_benchmark find_company_abv) do
      f = Fixtures.requests(name, t)
      actual = row(query(t, "crm." <> name, f.success))
      assert actual, name
      assert Map.take(actual, Map.keys(f.expected)) == f.expected
    end
  end

  @now ~U[2025-12-30 16:00:00.000000Z]
  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject><gesmes:Sender><gesmes:name>European Central Bank</gesmes:name></gesmes:Sender>
  <Cube><Cube time='2025-12-30'>
  <Cube currency='GBP' rate='1.075'/>
  <Cube currency='PLN' rate='4.3000'/>
  </Cube></Cube></gesmes:Envelope>
  """
  defp order(t), do: Fixtures.requests("confirm_booking", t).success

  defp summary(t, id),
    do: row(query(t, "crm.find_company_abv", %{company_id: id, surface: "detail"}))

  defp book(t, p), do: accepted(command(t, "crm.confirm_booking", p, Ecto.UUID.generate()))
  defp read(t, p), do: row(query(t, "crm.find_booking", %{booking_id: p.booking_id}))

  defp correct(p),
    do:
      Map.merge(p, %{
        expected_revision: 1,
        expected_prior_opportunity_version: 1,
        expected_prior_company_version: 1,
        reason: "terms"
      })

  defp setup_policy(t), do: Fixtures.requests("find_company_abv", t)

  defp change(p, changes) do
    line = hd(Jason.decode!(p.lines_json)["lines"])
    %{p | lines_json: Jason.encode!(%{format: 1, lines: [Map.merge(line, changes)]})}
  end

  test "open offers never enter FX coverage and one missing required quote withholds the sum" do
    t = member("orders")
    setup_policy(t)
    p = change(order(t), %{"currency_code" => "EUR"})
    assert summary(t, p.company_id)["state"] == "unknown"
    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(@xml, @now)

    offer =
      create(
        t,
        "crm.create_opportunity",
        %{
          company_id: p.company_id,
          amount: %{amount_micros: 10_000_000_000, currency_code: "USD"}
        },
        "opportunity_id"
      )

    book(t, p)

    assert %{
             "state" => "known",
             "total_micros" => 344_000_000_000,
             "currency_code" => "PLN",
             "publication_date" => "2025-12-30"
           } = summary(t, p.company_id)

    usd = change(p, %{"currency_code" => "USD", "months" => 1, "amount_micros" => 10_000_000_000})
    book(t, %{usd | booking_id: "second", opportunity_id: offer})
    r = summary(t, p.company_id)
    assert r["state"] == "incomplete" and is_nil(r["total_micros"])
  end

  test "only pages using conversion restart on a same-day ECB correction" do
    t = member("orders")
    domestic = setup_policy(t).success.company_id
    actor = EhosContract.Actor.credential("orders", CrmWeb.LiveCase.member_capabilities())
    foreign = change(order(t), %{"currency_code" => "EUR"})
    book(t, foreign)
    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(@xml, @now)

    read = fn company ->
      Crm.Bookings.Abv.page(actor, nil, fn false ->
        CrmWeb.ContractCall.row(actor, "crm.find_company_abv", %{
          company_id: company,
          surface: "table"
        })
      end)
    end

    {_, domestic_cut} = read.(domestic)
    {%{total_micros: 344_000_000_000}, foreign_cut} = read.(foreign.company_id)
    corrected = String.replace(@xml, "4.3000", "4.4000")
    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(corrected, DateTime.add(@now, 1))
    refute Crm.Bookings.Abv.stale?(actor, domestic_cut)
    assert Crm.Bookings.Abv.stale?(actor, foreign_cut)
    assert {%{total_micros: 352_000_000_000}, _} = read.(foreign.company_id)

    accepted(
      command(t, "crm.edit_opportunity", %{
        opportunity_id: foreign.opportunity_id,
        company_id: domestic
      })
    )

    assert Crm.Bookings.Abv.stale?(actor, domestic_cut)
  end

  test "moving A to B keeps B after erasing A and never falls back when B loses its opportunity" do
    t = member("orders")
    setup_policy(t)
    a = order(t)
    b = %{order(t) | booking_id: a.booking_id}
    book(t, a)
    old = Crm.Bookings.Register.head(a.booking_id)
    refute inspect(old.sealed) =~ "fixed_project"
    accepted(command(t, "crm.correct_booking", %{correct(b) | reason: "attribution"}))
    assert summary(t, a.company_id)["state"] == "unknown"

    for action <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{action}_company", %{company_id: a.company_id}))

    assert %{success: 3, failure: 0} = Oban.drain_queue(queue: :events)
    assert :ok = Crm.Bookings.Erase.company_destroyed(a)

    assert EhosContract.Personal.for_reading(Crm.Repo, [{:booking_evidence, old.subject_id}]) ==
             %{}

    assert read(t, b)["revision"] == 2
    assert summary(t, b.company_id)["total_micros"] == 80_000_000_000

    for action <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{action}_opportunity", %{opportunity_id: b.opportunity_id}))

    assert is_nil(Crm.Bookings.Register.head(b.booking_id).sealed)
    assert %{success: 2, failure: 0} = Oban.drain_queue(queue: :events)
    assert :ok = Crm.Bookings.Erase.opportunity_destroyed(b)
    assert is_nil(read(t, b))
    assert summary(t, b.company_id)["state"] == "unavailable"

    assert json_response(command(t, "crm.confirm_booking", b), 422) == %{
             "rejected" => "booking_identity_available"
           }
  end

  test "a missing benchmark stays missing until correction and the replacement remains pinned" do
    t = member("orders")
    setup_policy(t)

    p =
      change(order(t), %{
        "kind" => "ta_position",
        "basis" => "daily",
        "months" => 3,
        "amount_micros" => 850_000_000,
        "benchmark_revision" => 0
      })

    book(t, p)
    plan = Fixtures.requests("set_booking_day_benchmark", t).success

    for invalid <- [
          %{plan | confirmed: false},
          %{plan | source_code: "free text"},
          %{plan | source_code: String.duplicate("x", 100)}
        ] do
      assert json_response(command(t, "crm.set_booking_day_benchmark", invalid), 422) == %{
               "rejected" => "booking_benchmark_valid"
             }
    end

    accepted(command(t, "crm.set_booking_day_benchmark", plan))
    assert summary(t, p.company_id)["state"] == "incomplete"
    correction = change(correct(p), %{"benchmark_revision" => 1})
    accepted(command(t, "crm.correct_booking", correction))

    accepted(
      command(t, "crm.set_booking_day_benchmark", %{plan | expected_revision: 1, annual_days: 228})
    )

    assert summary(t, p.company_id)["total_micros"] == 48_237_500_000
  end

  test "every order mutation needs edit, exact retries and current sources" do
    t = member("orders")
    grants = CrmWeb.LiveCase.without(["crm.edit_opportunity"])

    for name <- ~w(confirm_booking correct_booking withdraw_booking) do
      p = Fixtures.requests(name, t).success
      action = "crm." <> name
      key = Ecto.UUID.generate()
      accepted(command(t, action, p, key))
      assert json_response(command(t, action, p, key), 200)["duplicate"]
      assert command(t, action, %{p | confirmed: false}, key).status == 409

      for token <- [
            credential("orders", grants),
            credential("orders", ["crm.edit_opportunity" | grants], %{
              "crm.edit_opportunity" => %{"opportunity_id" => [p.opportunity_id]}
            }),
            credential("orders", ["crm.edit_opportunity" | grants], %{}, act: %{"sub" => "other"})
          ] do
        assert command(token, action, p, key).status == 403
      end

      accepted(command(t, "crm.delete_company", %{company_id: p.company_id}))
      assert command(t, action, p, key).status == 409
    end
  end

  test "zero is known, restore invalidates reviews and relinking quarantines until repaired" do
    t = member("orders")
    p = change(order(t), %{"months" => 0})
    book(t, p)
    assert is_nil(summary(t, p.company_id))
    setup_policy(t)
    assert %{"state" => "known", "total_micros" => 0} = summary(t, p.company_id)

    for action <- ["delete", "restore"],
        do: accepted(command(t, "crm.#{action}_company", %{company_id: p.company_id}))

    assert json_response(command(t, "crm.correct_booking", correct(p)), 422)["rejected"] ==
             "booking_versions_current"

    b = order(t)

    accepted(
      command(t, "crm.edit_opportunity", %{
        opportunity_id: p.opportunity_id,
        company_id: b.company_id
      })
    )

    assert summary(t, p.company_id)["state"] == "unavailable"

    replacement = %{
      correct(p)
      | expected_prior_company_version: 3,
        expected_prior_opportunity_version: 2,
        expected_opportunity_version: 2,
        company_id: b.company_id,
        reason: "attribution"
    }

    accepted(command(t, "crm.correct_booking", replacement))
    assert summary(t, p.company_id)["state"] == "unknown"
    assert summary(t, b.company_id)["total_micros"] == 0
  end

  test "a reserved formula key stays a draft and cannot provide ABV" do
    t = member("orders")
    p = order(t)
    book(t, p)

    definition = %{
      key: "abv",
      name: "Bookings",
      abbreviation: "ABV",
      meaning: "Confirmed orders",
      record_kind: "company",
      output_type: "money",
      mode: "formula",
      read_scope: "explicit_grants",
      aggregation: "sum",
      surfaces: ["detail"]
    }

    accepted(
      command(t, "crm.define_metric", %{metric_id: Ecto.UUID.generate(), definition: definition})
    )

    assert is_nil(summary(t, p.company_id))

    assert json_response(
             command(t, "crm.define_metric", %{
               metric_id: Ecto.UUID.generate(),
               definition: %{definition | mode: "manual"}
             }),
             422
           )["rejected"] == "unique_metric_key"
  end

  test "no receipt reuse across actions or after even whitespace changes to terms" do
    t = member("orders")
    p = order(t)
    key = Ecto.UUID.generate()
    accepted(command(t, "crm.confirm_booking", p, key))

    assert command(t, "crm.confirm_booking", %{p | lines_json: p.lines_json <> " "}, key).status ==
             409

    assert command(t, "crm.correct_booking", correct(p), key).status == 409
    assert read(t, p)["revision"] == 1
  end

  test "authority is required before malformed inputs and caller-supplied host fields fail" do
    t = member("orders")
    p = order(t)
    token = credential("reader", ["crm.confirm_booking"])
    assert command(token, "crm.confirm_booking", %{}).status == 403
    assert command(t, "crm.confirm_booking", Map.put(p, :subject_id, "other")).status == 422
    assert is_nil(read(t, p))
  end
end
