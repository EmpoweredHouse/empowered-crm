defmodule CrmWeb.OpportunitiesLiveTest do
  use CrmWeb.LiveCase

  test "a member creates an opportunity, owned by them", %{conn: conn} do
    {:ok, view, _html} = live(signed_in(conn), ~p"/opportunities")
    view |> element("#add-opportunity") |> render_click()

    {:ok, view, _html} =
      view
      |> form("#opportunity-form",
        opportunity: %{
          name: "Airbnb renewal",
          amount: "1250.50",
          currency: "usd",
          stage: "meeting"
        }
      )
      |> render_submit()
      |> follow_redirect(signed_in(conn))

    assert view |> element("#opportunity-stage") |> render() =~ "Meeting"
    assert view |> element("#opportunity-owner") |> render() =~ "member-tim"
    assert render(view) =~ "1,250.50 USD"
  end

  test "the table filters by stage", %{conn: conn} do
    new = given("crm.create_opportunity", %{name: "New one"}, :opportunity_id)
    won = given("crm.create_opportunity", %{name: "Won", stage: "customer"}, :opportunity_id)

    {:ok, view, _html} = live(signed_in(conn), ~p"/opportunities?stage=customer")
    assert has_element?(view, "#opportunity-#{won}")
    refute has_element?(view, "#opportunity-#{new}")
  end

  test "an opportunity moves to another column of the board", %{conn: conn} do
    id = given("crm.create_opportunity", %{name: "Airbnb renewal"}, :opportunity_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/opportunities/board")
    assert has_element?(view, "#column-new #card-#{id}")

    view |> element("#move-#{id}") |> render_change(%{opportunity_id: id, stage: "proposal"})
    assert has_element?(view, "#column-proposal #card-#{id}")

    # The drag and drop sends the same event; a move to its own stage is the contract's refusal.
    html = render_hook(view, "move", %{opportunity_id: id, stage: "proposal"})
    assert html =~ "An opportunity moves to a stage it is not in"
  end

  test "a member who may not move sees cards without their menu", %{conn: conn} do
    id = given("crm.create_opportunity", %{name: "Airbnb renewal"}, :opportunity_id)
    conn = signed_in(conn, "member-ann", without(["crm.move_opportunity"]))
    {:ok, view, _html} = live(conn, ~p"/opportunities/board")

    assert has_element?(view, "#card-#{id}")
    refute has_element?(view, "#move-#{id}")
  end

  test "an opportunity's page moves its stage and shows its timeline", %{conn: conn} do
    id = given("crm.create_opportunity", %{name: "Airbnb renewal"}, :opportunity_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/opportunities/#{id}")

    view |> form("#move-opportunity", %{stage: "screening"}) |> render_change()
    assert view |> element("#opportunity-stage") |> render() =~ "Screening"

    EhosContract.Testing.drain()
    {:ok, view, _html} = live(signed_in(conn), ~p"/opportunities/#{id}")
    assert view |> element("#timeline") |> render() =~ "Opportunity moved to a stage"
  end

  test "the board says its amounts are in several currencies rather than adding them", %{
    conn: conn
  } do
    given("crm.create_opportunity", %{
      name: "A",
      amount: %{amount_micros: 1_000_000_000, currency_code: "EUR"}
    })

    given("crm.create_opportunity", %{
      name: "B",
      amount: %{amount_micros: 2_000_000_000, currency_code: "USD"}
    })

    {:ok, view, _html} = live(signed_in(conn), ~p"/opportunities/board")
    summary = view |> element("#board-summary") |> render()
    assert summary =~ "Total amount"
    assert summary =~ "Several currencies"
    assert view |> element("#column-new") |> render() =~ "Several currencies"
  end
end
