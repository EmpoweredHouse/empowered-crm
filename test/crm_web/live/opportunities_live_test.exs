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

  test "retrying a recovered create form keeps one opportunity and a new form creates another", %{
    conn: conn
  } do
    path = "/opportunities/board"
    draft = disconnected_form(conn, path)
    {:ok, first, _} = live(signed_in(conn), path)
    render_submit(first, "add", draft)

    {:ok, recovered, _} = live(signed_in(conn), path)
    render_change(recovered, "draft", draft)
    recovered |> form("#opportunity-form") |> render_submit()
    assert card_count(recovered) == 1
    refute has_element?(recovered, "#opportunity-form")

    render_click(element(recovered, "#add-opportunity"))
    recovered |> form("#opportunity-form", opportunity: %{name: "Renewal"}) |> render_submit()
    assert card_count(recovered) == 2
  end

  test "a changed retry keeps the unsaved amount and never replaces a later form", %{conn: conn} do
    path = "/opportunities/board"
    draft = disconnected_form(conn, path)
    {:ok, first, _} = live(signed_in(conn), path)
    render_submit(first, "add", draft)
    {:ok, view, _} = live(signed_in(conn), path)
    render_change(view, "draft", draft)

    for _ <- 1..2 do
      view |> form("#opportunity-form", opportunity: %{amount: "15"}) |> render_submit()
      assert render(view) =~ "Changes were not saved"
      assert has_element?(view, "#opportunity_amount[value='15']")
      assert has_element?(view, "#board article", "12.00 PLN")
      assert card_count(view) == 1
    end

    render_click(element(view, "#add-opportunity"))
    render_click(element(view, "#add-opportunity"))
    render_change(view, "draft", draft)
    assert has_element?(view, "#opportunity_name[value='']")
    render_submit(view, "add", draft)
    assert has_element?(view, "#opportunity_name[value='']")
  end

  defp card_count(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#board [id^=card-]")
    |> Enum.count()
  end

  test "the board recovers unsaved fields only for the same editor with create access", %{
    conn: conn
  } do
    path = "/opportunities/board"
    draft = disconnected_form(conn, path)
    {:ok, same, _} = live(signed_in(conn), path)
    render_change(same, "draft", draft)
    assert has_element?(same, "#opportunity_name[value=Renewal]")
    assert has_element?(same, "#opportunity_currency[value=PLN]")

    for other <- [
          signed_in(conn, "member-ann"),
          signed_in(conn, "member-tim", without(["crm.create_opportunity"]))
        ] do
      {:ok, view, _} = live(other, path)
      render_change(view, "draft", draft)
      refute has_element?(view, "#opportunity_name")
      refute render(view) =~ "Renewal"
    end
  end

  test "a pending save from the previous editor is discarded even before another change", %{
    conn: conn
  } do
    for path <- ["/opportunities/board", "/opportunities"] do
      draft = disconnected_form(conn, path)
      other = signed_in(conn, "member-ann")
      {:ok, view, _} = live(other, path)
      render_click(element(view, "#add-opportunity"))
      render_submit(view, "add", draft)
      refute has_element?(view, "#opportunity_name")
      render_click(element(view, "#add-opportunity"))
      assert has_element?(view, "#opportunity_name[value='']")
      {:ok, _, html} = live(other, path)
      refute html =~ "Renewal"
    end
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

  defp disconnected_form(conn, path) do
    {:ok, view, _} = live(signed_in(conn), path)
    render_click(element(view, "#add-opportunity"))

    [editor] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#opportunity-form input[type=hidden][name=editor]")
      |> LazyHTML.attribute("value")

    %{
      "editor" => editor,
      "opportunity" => %{
        "name" => "Renewal",
        "amount" => "12",
        "currency" => "PLN",
        "stage" => "new"
      }
    }
  end
end
