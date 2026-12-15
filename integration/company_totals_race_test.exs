defmodule Crm.CompanyTotalsRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  import Phoenix.LiveViewTest
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2]
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  @endpoint CrmWeb.Endpoint
  setup {Crm.Mocks, :setup_mocks}

  setup do
    assert "crm_testgro81race" <> suffix = Repo.config()[:database]
    assert suffix != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    EhosContract.Subscription.register!(Repo)
    assert Repo.aggregate("companies", :count) == 0
    :ok
  end

  test "a committed off-page change cannot split the open table, and navigation restarts" do
    t = member("reader")
    policy = Crm.DeclarationFixtures.requests("find_company_abv", t)
    id = policy.expected["metric_id"]
    for i <- 1..25, do: create(t, "crm.add_company", %{name: "A #{i}"}, "company_id")
    last = create(t, "crm.add_company", %{name: "Z last"}, "company_id")

    change = %{
      company_id: last,
      name: "Z last",
      annual_revenue: %{currency_code: "PLN", amount_micros: 42}
    }

    read = fn -> rows(query(t, "crm.company_directory_totals", %{group_by: "owner"})) end

    Crm.ReadModels.consistent(fn ->
      assert [["repeatable read"]] = Repo.query!("SHOW transaction_isolation").rows
      assert [%{"company_count" => 27, "known_revenue_count" => 0}, _] = before = read.()

      writer =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn -> command(t, "crm.edit_company", change) end)
        end)

      accepted(Task.await(writer, 5000))
      assert read.() == before
    end)

    assert [%{"known_revenue_count" => 1}, _] = read.()
    {view, signed} = table(id)
    assert page?(view, 1)
    first = state(view)

    assert [%{company_count: 27, known_count: 1, known_subtotal_micros: 80_000_000_000}, _] =
             first.abv_totals

    assert [%{company_count: 27, known_revenue_count: 1}, _] = first.directory_totals
    assert length(first.rows) == 25
    next(view)
    assert page?(view, 2)
    second = state(view)
    second_url = assert_patch(view)
    assert length(second.rows) == 2

    assert second.directory_totals == first.directory_totals and
             second.abv_totals == first.abv_totals

    assert length(Enum.uniq_by(first.rows ++ second.rows, & &1.company_id)) == 27
    assert has_element?(view, "td", "PLN")

    accepted(
      command(t, "crm.assign_account_owner", %{
        company_id: hd(first.rows).company_id,
        account_owner_id: "reader"
      })
    )

    send(view.pid, :directory_access)
    assert page?(view, 1)
    assert [_, _, %{account_owner_id: "reader", company_count: 1}] = state(view).directory_totals

    accepted(
      command(t, "crm.edit_company", %{
        change
        | annual_revenue: %{currency_code: "EUR", amount_micros: 17}
      })
    )

    next(view)
    assert page?(view, 1)

    assert [%{revenue_by_currency: [%{currency_code: "EUR", amount_micros: 17}]} | _] =
             state(view).directory_totals

    next(view)
    assert page?(view, 2)
    create(t, "crm.add_company", %{name: "A new"}, "company_id")
    send(view.pid, :directory_access)
    assert page?(view, 1)
    assert [%{company_count: 28} | _] = state(view).abv_totals
    render_patch(view, second_url)
    assert page?(view, 1)

    view |> element("#directory-fields") |> render_click()
    view |> element("#column-revenue") |> render_click()
    assert state(view).directory_totals == []
    assert [%{company_count: 28} | _] = state(view).abv_totals

    EhosContract.Auth.Testing.sign_out(
      Plug.Conn.get_session(signed, EhosContract.Auth.Session.session_key())
    )

    send(view.pid, :directory_access)
    assert has_element?(view, "#directory-paused")
    assert %{abv_totals: [], directory_totals: [], rows: [], value_cells: cells} = state(view)
    assert cells == %{}
  end

  defp state(view), do: :sys.get_state(view.pid).socket.assigns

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
    view |> form("#company-group", dimension: "owner") |> render_change()
    assert_patch(view)
    {view, signed}
  end
end
