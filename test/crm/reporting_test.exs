Hammox.defmock(Crm.Reporting.FeedMock, for: Crm.Reporting.Client)

defmodule Crm.ReportingTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing
  alias Crm.Reporting.{Feed, Calendar, Conversion, Import, Status}
  @write "crm.set_reporting_currency"
  @read "crm.find_reporting_currency"
  @choice %{reporting_id: "organization", expected_revision: 0, currency_code: "PLN"}
  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)

  test "only an explicit direct grant changes the singleton and retries do not advance it" do
    reader = Testing.credential("reader", [@read])
    admin = Testing.credential("admin", [@write])
    assert row(query(reader, @read, %{}))["revision"] == 0
    assert query(admin, @read, %{}).status == 403
    assert query(reader, "crm.list_opportunities", %{}).status == 403
    before = count()

    for token <- [
          reader,
          Testing.credential("admin", [@write], %{@write => %{"reporting_id" => ["organization"]}}),
          Testing.credential("admin", [@write], %{}, act: %{"sub" => "other"})
        ] do
      assert command(token, @write, @choice, Ecto.UUID.generate()).status == 403
    end

    for {reason, input} <-
          Crm.DeclarationFixtures.requests("set_reporting_currency", nil).refusals do
      assert json_response(command(admin, @write, input, Ecto.UUID.generate()), 422) == %{
               "rejected" => reason
             }
    end

    assert count() == before
    key = Ecto.UUID.generate()
    for _ <- 1..2, do: accepted(command(admin, @write, @choice, key))
    assert command(admin, @write, @choice, Ecto.UUID.generate()).status == 422
    assert command(admin, @write, %{@choice | currency_code: "EUR"}, key).status == 409
    assert command(reader, @write, @choice, key).status == 403
    assert count() == before + 1
    assert row(query(reader, @read, %{}))["revision"] == 1
  end

  test "even a literal grant cannot record observations" do
    cap = "crm.ecb_reference_rates_observed"
    token = Testing.credential("reader", [cap])
    before = count()

    for path <- ["records", "commands"] do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("content-type", "application/json")
        |> post("/api/#{path}/#{cap}", "{}")

      assert conn.status in [403, 404]
    end

    assert count() == before
  end

  @now ~U[2025-12-30 16:00:00.000000Z]
  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject><gesmes:Sender><gesmes:name>European Central Bank</gesmes:name></gesmes:Sender>
  <Cube><Cube time='2025-12-30'>
  <Cube currency='USD' rate='1.075'/>
  <Cube currency='PLN' rate='4.3000'/>
  </Cube></Cube></gesmes:Envelope>
  """
  test "immutable daily evidence survives duplicates, invalid responses and late corrections" do
    assert {:ok, :recorded} = Import.ingest(@xml, @now)
    first = Status.current().observation_id
    table = Crm.Reporting.Tables.get(first)
    assert table.canonical_quotes == "PLN=4.3,USD=1.075"
    assert table.digest == "3b47605943b01c0720548461383d4b93a48354d31e58694e60aabb2b4320d1f5"
    assert {:ok, :duplicate} = Import.ingest(@xml, @now)

    for invalid <- [
          "<!DOCTYPE x>" <> @xml,
          @xml <> "x",
          String.duplicate("x", 32769),
          String.replace(@xml, "PLN", "USD"),
          String.replace(@xml, "12-30", "12-31"),
          String.replace(@xml, "12-30", "12-25"),
          String.replace(@xml, "1.075", "0"),
          String.replace(@xml, "1.075", "1e4")
        ] do
      assert {:error, :invalid} = Feed.parse(invalid, @now)
    end

    assert {:error, :regression} = Import.ingest(String.replace(@xml, "12-30", "12-29"), @now)

    assert {:ok, :recorded} =
             Import.ingest(String.replace(@xml, "4.3000", "4.2"), DateTime.add(@now, 1))

    assert {:error, :superseded} = Import.ingest(@xml, DateTime.add(@now, 2))
    assert {:error, :superseded} = Import.ingest(String.replace(@xml, "4.3000", "4.1"), @now)
    assert Crm.Reporting.Tables.get(Status.current().observation_id).corrects_id == first
    assert Crm.Reporting.Tables.get(first) == table
  end

  test "Berlin warning follows DST, weekends and TARGET holidays" do
    assert Calendar.expected(~U[2026-03-30 15:59:59Z]) == ~D[2026-03-27]
    assert Calendar.expected(~U[2026-03-30 16:00:00Z]) == ~D[2026-03-30]
    assert Calendar.expected(~U[2026-10-26 16:59:59Z]) == ~D[2026-10-23]
    assert Calendar.expected(~U[2026-10-26 17:00:00Z]) == ~D[2026-10-26]
    assert Calendar.expected(~U[2026-04-06 20:00:00Z]) == ~D[2026-04-02]
    assert Calendar.expected(~U[2026-05-03 20:00:00Z]) == ~D[2026-04-30]
    assert Calendar.expected(~U[2026-12-27 20:00:00Z]) == ~D[2026-12-24]
    assert Calendar.expected(~U[2027-01-01 20:00:00Z]) == ~D[2026-12-31]
  end

  defp money(n, c), do: %{amount_micros: n, currency_code: c}

  test "ties to even per line, never fill gaps, never overflow" do
    for {n, want} <- [{1, 0}, {3, 2}, {5, 2}, {7, 4}, {-3, -2}, {-5, -2}] do
      assert Conversion.line(money(n, "USD"), "EUR", %{"USD" => 2, "EUR" => 1}) == want
    end

    assert Conversion.line(money(7, "PLN"), "PLN", %{}) == 7
    assert Conversion.total([money(7, "PLN"), money(2, "USD")], "PLN", %{}) == :incomplete

    assert Conversion.total(
             [money(9_223_372_036_854_775_807, "EUR"), money(1, "EUR")],
             "EUR",
             %{}
           ) == :incomplete

    assert Conversion.line(money(9_223_372_036_854_775_807, "EUR"), "PLN", %{
             "EUR" => 1,
             "PLN" => 4
           }) == :incomplete

    {:ok, table} = Feed.parse(@xml, @now)

    assert Conversion.total(
             [money(80_000_000_000, "EUR"), money(10_000_000_000, "USD")],
             "PLN",
             Conversion.quotes(table)
           ) == 384_000_000_000
  end

  test "a pinned forecast reauthorizes pages and replays earlier amounts after corrections and setting changes" do
    alias Crm.Reporting.Forecast

    actor =
      EhosContract.Actor.credential("reader", [
        @read,
        "crm.list_opportunities",
        "crm.find_opportunity"
      ])

    token = member("editor")

    id =
      create(
        token,
        "crm.create_opportunity",
        %{name: "Forecast", amount: money(1_000_000, "EUR")},
        "opportunity_id"
      )

    assert {:error, :unset} = Forecast.current(actor)
    accepted(command(token, @write, @choice, Ecto.UUID.generate()))
    assert {:ok, %{total: :incomplete}} = Forecast.current(actor)
    assert {:ok, :recorded} = Import.ingest(@xml, @now)
    assert {:ok, %{total: 4_300_000, pin: pin, delayed: true}} = Forecast.current(actor)
    assert {:ok, [{^id, 4_300_000}]} = Forecast.page(actor, pin, 0)

    accepted(
      command(
        token,
        "crm.move_opportunity",
        %{opportunity_id: id, stage: "meeting"},
        Ecto.UUID.generate()
      )
    )

    assert {:error, :restart} = Forecast.page(actor, pin, 0)
    assert {:ok, %{pin: changed}} = Forecast.current(actor)
    refute changed == pin

    assert {:ok, :recorded} =
             Import.ingest(String.replace(@xml, "4.3000", "4.2"), DateTime.add(@now, 1))

    assert {:error, :restart} = Forecast.page(actor, pin, 0)
    assert {:error, :restart} = Forecast.page(actor, changed, 0)
    assert {:ok, %{total: 4_200_000}} = Forecast.current(actor)

    accepted(
      command(
        token,
        @write,
        %{@choice | expected_revision: 1, currency_code: "EUR"},
        Ecto.UUID.generate()
      )
    )

    accepted(
      command(
        token,
        "crm.edit_opportunity",
        %{opportunity_id: id, name: "Changed", amount: money(2_000_000, "EUR")},
        Ecto.UUID.generate()
      )
    )

    assert {:ok, %{total: 2_000_000}} = Forecast.current(actor)
    assert {:ok, %{total: 4_300_000}} = Forecast.explain(actor, pin)

    assert {:error, :unavailable} =
             Forecast.explain(EhosContract.Actor.credential("reader", [@read]), pin)

    accepted(
      command(token, "crm.delete_opportunity", %{opportunity_id: id}, Ecto.UUID.generate())
    )

    assert {:error, :unavailable} = Forecast.explain(actor, pin)
  end

  test "concurrent identical imports and competing choices preserve one setting and one observation" do
    token = Testing.credential("manager", [@write])
    before = count()

    tasks =
      for f <- [
            fn -> Import.ingest(@xml, @now) end,
            fn -> Import.ingest(@xml, @now) end,
            fn -> command(token, @write, @choice, Ecto.UUID.generate()).status end,
            fn ->
              command(token, @write, %{@choice | currency_code: "EUR"}, Ecto.UUID.generate()).status
            end
          ] do
        Task.async(fn ->
          receive do
            :go -> f.()
          end
        end)
      end

    Enum.each(tasks, &send(&1.pid, :go))
    assert Enum.sort(Task.await_many(tasks)) == [200, 422, {:ok, :duplicate}, {:ok, :recorded}]
    assert count() == before + 2
    assert %{revision: 1, publication_date: ~D[2025-12-30]} = Status.current()
  end

  test "an outage leaves the last observation usable, then a valid refresh and projection replay recover" do
    alias Crm.Reporting.{FeedMock, Refresh, Tables}
    Hammox.expect(FeedMock, :fetch, fn -> {:ok, @xml} end)
    assert :ok = Refresh.refresh(FeedMock)
    token = Testing.credential("reader", [@read])
    latest = Status.current()
    original = Tables.get(latest.observation_id)
    Hammox.expect(FeedMock, :fetch, fn -> {:error, :unavailable} end)
    assert {:error, :unavailable} = Refresh.refresh(FeedMock)
    Hammox.expect(FeedMock, :fetch, fn -> {:ok, "invalid"} end)
    assert {:error, :invalid} = Refresh.refresh(FeedMock)
    assert latest == Status.current()
    job = Oban.Worker.to_string(Refresh)
    Crm.Repo.insert!(%Oban.Job{worker: job, args: %{}, state: "retryable", attempted_at: @now})
    assert row(query(token, @read, %{}))["refresh_failed"]
    Hammox.expect(FeedMock, :fetch, fn -> {:ok, @xml} end)
    assert :ok = Refresh.refresh(FeedMock)

    Crm.Repo.insert!(%Oban.Job{
      worker: job,
      args: %{},
      state: "completed",
      attempted_at: DateTime.add(@now, 1)
    })

    refute row(query(token, @read, %{}))["refresh_failed"]
    Hammox.expect(FeedMock, :fetch, 0, fn -> {:error, :unavailable} end)
    EhosContract.Subscription.register!(Crm.Repo)

    for model <- ["ecb_tables", "reporting_status"] do
      key = "crm.reporting_currency:read_model:" <> model
      assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
      assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    end

    assert latest == Status.current()
    assert original == Tables.get(latest.observation_id)
  end
end
