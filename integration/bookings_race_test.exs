defmodule Crm.BookingsRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.{Subscription, Testing}

  import Phoenix.LiveViewTest
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2]
  @endpoint CrmWeb.Endpoint

  setup {Crm.Mocks, :setup_mocks}

  setup_all do
    assert "crm_testgro72race" <> suffix = Repo.config()[:database]
    assert suffix != ""

    Sandbox.unboxed_run(Repo, fn ->
      Subscription.register!(Repo)
      fixture = Crm.DeclarationFixtures.requests("find_company_abv", member("reader"))
      t = member("reader")
      order = Crm.DeclarationFixtures.requests("confirm_booking", t).success
      company = create(t, "crm.add_company", %{name: "A domestic"}, "company_id")
      opportunity = create(t, "crm.create_opportunity", %{company_id: company}, "opportunity_id")

      accepted(
        command(t, "crm.confirm_booking", %{
          order
          | company_id: company,
            opportunity_id: opportunity
        })
      )

      {:ok, metric: fixture.expected["metric_id"]}
    end)
  end

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    Subscription.register!(Repo)
    {:ok, t: member("race")}
  end

  test "a correction commits between two cell reads without changing the open snapshot", %{t: t} do
    p = Crm.DeclarationFixtures.requests("correct_booking", t).success
    actor = EhosContract.Actor.credential("reader", CrmWeb.LiveCase.member_capabilities())

    read = fn ->
      CrmWeb.ContractCall.row(actor, "crm.find_company_abv", %{
        company_id: p.company_id,
        surface: "table"
      })
    end

    changed = %{p | lines_json: String.replace(p.lines_json, "20000000000", "10000000000")}

    {:ok, cut} =
      Crm.Bookings.Abv.page(actor, nil, fn false ->
        assert [["repeatable read"]] = Repo.query!("SHOW transaction_isolation").rows
        assert %{total_micros: 80_000_000_000} = before = read.()

        writer =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn -> command(t, "crm.correct_booking", changed) end)
          end)

        accepted(Task.await(writer, 5000))
        assert read.() == before
        :ok
      end)

    assert Crm.Bookings.Abv.stale?(actor, cut)
    assert %{total_micros: 40_000_000_000} = read.()
  end

  test "a transfer during navigation and a correction on refresh both restart page one", %{
    t: t,
    metric: id
  } do
    p = Crm.DeclarationFixtures.requests("correct_booking", t).success
    first = create(t, "crm.add_company", %{name: "A transfer"}, "company_id")
    source = create(t, "crm.create_opportunity", %{company_id: first}, "opportunity_id")

    accepted(
      command(t, "crm.correct_booking", %{
        p
        | company_id: first,
          opportunity_id: source,
          reason: "attribution"
      })
    )

    destination = create(t, "crm.add_company", %{name: "ZZ destination"}, "company_id")

    opportunity =
      create(t, "crm.create_opportunity", %{company_id: destination}, "opportunity_id")

    for n <- 1..26, do: create(t, "crm.add_company", %{name: "Middle #{n}"}, "company_id")
    {view, _} = table(id)
    assert page?(view, 1)
    assert has_element?(view, "tr", "A transfer")
    refute has_element?(view, "tr", "ZZ destination")

    transfer = %{
      p
      | expected_revision: 2,
        company_id: destination,
        opportunity_id: opportunity,
        reason: "attribution"
    }

    accepted(command(t, "crm.correct_booking", transfer))
    next(view)
    assert page?(view, 1)
    next(view)
    assert page?(view, 2)
    assert has_element?(view, "tr", "ZZ destination")

    accepted(
      command(t, "crm.correct_booking", %{transfer | expected_revision: 3, reason: "terms"})
    )

    send(view.pid, :directory_access)
    assert page?(view, 1)
    refute has_element?(view, "#directory-paused")
  end

  test "domestic refresh survives a failed ECB retry and revocation clears the open table", %{
    metric: id
  } do
    {view, signed} = table(id)
    assert has_element?(view, "td", "PLN")

    Repo.insert!(%Oban.Job{
      worker: Oban.Worker.to_string(Crm.Reporting.Refresh),
      args: %{},
      state: "retryable",
      attempted_at: DateTime.utc_now()
    })

    assert Crm.Reporting.Refresh.failed?()
    assert has_element?(view, "#workspace-views")
    view |> element("#workspace-menu") |> render_click()
    assert has_element?(view, "td", "PLN")
    refute has_element?(view, "#directory-paused")
    refute has_element?(view, "#workspace-views")
    send(view.pid, :directory_access)
    assert has_element?(view, "td", "PLN")

    EhosContract.Auth.Testing.sign_out(
      Plug.Conn.get_session(signed, EhosContract.Auth.Session.session_key())
    )

    view |> element("#workspace-menu") |> render_click()
    refute has_element?(view, "td", "PLN")
    assert has_element?(view, "#directory-paused")
  end

  defp page?(view, number),
    do: has_element?(view, "nav[aria-label='Directory pages']", "Page #{number} ·")

  defp next(view), do: view |> element("[phx-click='directory:next']") |> render_click()

  defp table(id) do
    Sandbox.mode(Repo, {:shared, self()})
    signed = CrmWeb.LiveCase.signed_in(build_conn(), Ecto.UUID.generate())
    {:ok, view, _} = live(signed, "/companies")

    for selector <- [
          "#workspace-menu",
          "[phx-click='workspace:field'][phx-value-id='metric:#{id}']",
          "#workspace-publish"
        ] do
      view |> element(selector) |> render_click()
    end

    view |> form("#workspace-review") |> render_submit()
    {view, signed}
  end

  for change <- [:restore, :destroy, :duplicate, :withdraw, :relink] do
    test "waiting order observes committed #{change}", %{t: t} do
      run_race(unquote(change), t)
    end
  end

  defp run_race(change, t) do
    p = Crm.DeclarationFixtures.requests("correct_booking", t).success
    q = Crm.DeclarationFixtures.requests("confirm_booking", t).success

    waiter = fn ->
      if change == :duplicate,
        do: command(t, "crm.confirm_booking", q),
        else: command(t, "crm.correct_booking", p)
    end

    {first, other} =
      race(waiter, fn ->
        case change do
          :duplicate ->
            command(t, "crm.confirm_booking", %{
              q
              | company_id: p.company_id,
                opportunity_id: p.opportunity_id
            })

          :withdraw ->
            command(
              t,
              "crm.withdraw_booking",
              Map.drop(%{p | reason: "cancelled"}, [
                :expected_prior_company_version,
                :expected_prior_opportunity_version,
                :effective_date,
                :lines_json
              ])
            )

          :relink ->
            command(t, "crm.edit_opportunity", %{
              company_id: q.company_id,
              opportunity_id: p.opportunity_id
            })

          _ ->
            accepted(command(t, "crm.delete_company", %{company_id: p.company_id}))
            command(t, "crm.#{change}_company", %{company_id: p.company_id})
        end
      end)

    accepted(first)
    assert other.status == 422
  end

  test "an erased current revision stays reserved through repeated replay", %{t: t} do
    p = Crm.DeclarationFixtures.requests("correct_booking", t).success
    accepted(command(t, "crm.correct_booking", p))
    current = Crm.Bookings.Register.head(p.booking_id)
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_booking_evidence)

    assert {:ok, :erased} =
             EhosContract.erase(:booking_evidence, current.subject_id, actor: actor)

    for _ <- 1..2 do
      name = "crm.bookings:read_model:booking_register"
      assert :ok = Subscription.rebuild(Repo, name)
      assert %{failing: []} = Testing.drain(only: [name])
      assert %{revision: 2, sealed: nil} = Crm.Bookings.Register.head(p.booking_id)
      assert is_nil(row(query(t, "crm.find_booking", %{booking_id: p.booking_id})))
    end
  end

  test "a concurrent annual plan invalidates a reviewed missing pin", %{t: t} do
    p = Crm.DeclarationFixtures.requests("confirm_booking", t).success

    daily =
      hd(Jason.decode!(p.lines_json)["lines"])
      |> Map.merge(%{"basis" => "daily", "kind" => "ta_position", "benchmark_revision" => 0})

    p = %{p | lines_json: Jason.encode!(%{format: 1, lines: [daily]})}
    plan = Crm.DeclarationFixtures.requests("set_booking_day_benchmark", t).success

    {first, other} =
      race(fn -> command(t, "crm.confirm_booking", p) end, fn ->
        command(t, "crm.set_booking_day_benchmark", plan)
      end)

    accepted(first)

    assert Phoenix.ConnTest.json_response(other, 422) == %{
             "rejected" => "booking_benchmark_current"
           }
  end

  defp race(waiter, winner) do
    parent = self()

    {:ok, {first, task}} =
      Repo.transaction(fn ->
        :ok = EhosContract.Store.lock(Repo)

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
              send(parent, {:waiting, pid})
              waiter.()
            end)
          end)

        assert_receive {:waiting, pid}, 5000
        wait_for_lock(pid, System.monotonic_time(:millisecond) + 3000)
        {winner.(), task}
      end)

    {first, Task.await(task)}
  end

  defp wait_for_lock(pid, deadline) do
    assert System.monotonic_time(:millisecond) < deadline

    case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows do
      [[true]] -> :ok
      [[false]] -> wait_for_lock(pid, deadline)
    end
  end
end
