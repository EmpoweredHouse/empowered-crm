defmodule CrmWeb.ReportingTest do
  use CrmWeb.LiveCase
  alias CrmWeb.Live.Records
  @path "/settings/accounts?section=reporting"
  @read "crm.find_reporting_currency"
  @write "crm.set_reporting_currency"
  test "a second tab cannot silently overwrite the first choice", %{conn: conn} do
    admin = signed_in(conn, "admin", [@read, @write])
    {:ok, a, _} = live(admin, @path)
    {:ok, b, _} = live(admin, @path)

    assert a |> form("#reporting-form", currency: "PLN") |> render_submit() =~
             "Reporting currency saved"

    assert b |> form("#reporting-form", currency: "USD") |> render_submit() =~ "Could not save"
    assert render(b) =~ "Revision 1"
    assert b |> form("#reporting-form", currency: "USD") |> render_submit() =~ "Revision 2"
    {:ok, reader, _} = live(signed_in(conn, "reader", [@read]), @path)
    refute has_element?(reader, "#reporting-form")
    assert has_element?(reader, "strong", "USD")
    {:ok, _, html} = live(signed_in(conn, "denied", [@write]), @path)
    assert html =~ "need permission"
    refute html =~ "Revision 2"
  end

  test "blank, zero and malformed monetary pairs remain distinct" do
    assert Records.money("", "") == nil

    for pair <- [
          {"", "EUR"},
          {"1", nil},
          {"bad", "EUR"},
          {"1.1234567", "EUR"},
          {"1e100", "USD"},
          {"0", "us"},
          {"9223372036854.775808", "EUR"}
        ] do
      assert Records.money(elem(pair, 0), elem(pair, 1)) == :invalid_money
    end

    for value <- ["0", "-0.000001", "1.000009", "9223372036854.775807"] do
      amount = Records.money(value, "eur")
      assert Records.amount(amount) == value
      assert String.ends_with?(Records.money(amount), " EUR")
    end

    assert Records.money(Records.money("-0.000001", "PLN")) == "-0.000001 PLN"
  end

  test "company and pipeline forms reject missing currency without creating a record", %{
    conn: conn
  } do
    for {path, kind, key} <- [
          {"/companies", "company", "revenue"},
          {"/opportunities", "opportunity", "amount"}
        ] do
      {:ok, view, _} = live(signed_in(conn), path)
      render_hook(view, "toggle_add", %{})
      params = %{"name" => "Example", key => "40", "currency" => ""}

      assert render_submit(form(view, "##{kind}-form", %{kind => params})) =~
               "three-letter currency"

      assert render_submit(
               form(view, "##{kind}-form", %{
                 kind => %{params | key => "broken", "currency" => "PLN"}
               })
             ) =~
               "three-letter currency"
    end
  end

  test "a blank with PLN is neither a second currency nor a conversion", %{conn: conn} do
    given("crm.create_opportunity", %{name: "Blank"})
    given("crm.create_opportunity", %{name: "Local", amount: Records.money("1000.50", "PLN")})
    {:ok, view, _} = live(signed_in(conn), "/opportunities/board")
    refute has_element?(view, "#board-summary", "Several currencies")
    assert has_element?(view, "#board-summary", "Missing amount")
    given(@write, %{reporting_id: "organization", expected_revision: 0, currency_code: "PLN"})
    send(view.pid, :refresh_board)
    assert has_element?(view, "#board-summary", "Incomplete · Missing amount")
    refute has_element?(view, "#board-summary", "Publication delayed")
    refute has_element?(view, "#board-summary", "1,000.50")
    given("crm.create_opportunity", %{name: "Foreign", amount: Records.money("1", "EUR")})
    send(view.pid, :refresh_board)
    assert has_element?(view, "#board-summary", "Missing exchange rate")
  end

  test "exhausted attempts do not promise a pending retry", %{conn: conn} do
    Crm.Repo.insert!(%Oban.Job{
      worker: Oban.Worker.to_string(Crm.Reporting.Refresh),
      args: %{},
      state: "discarded",
      attempted_at: DateTime.utc_now()
    })

    {:ok, view, _} = live(signed_in(conn), @path)
    assert has_element?(view, "[role=status]", "Refresh failed")
    refute render(view) =~ "retries are scheduled"
  end

  test "an open board loses and regains grants while the permitted draft survives", %{conn: conn} do
    given(@write, %{reporting_id: "organization", expected_revision: 0, currency_code: "PLN"})
    given("crm.create_opportunity", %{name: "Local", amount: Records.money("23", "PLN")})
    admin = signed_in(conn)
    {:ok, view, _} = live(admin, "/opportunities/board")
    assert has_element?(view, "#board-summary", "23.00 PLN")
    render_click(element(view, "#add-opportunity"))
    render_change(form(view, "#opportunity-form", opportunity: %{name: "Draft"}))
    renew(admin, without([@read]))
    send(view.pid, :refresh_board)
    assert has_element?(view, "#board-summary", "Reporting unavailable")
    assert has_element?(view, "#opportunity_name[value=Draft]")
    assert has_element?(view, "#board", "Local")
    renew(admin, [])
    send(view.pid, :refresh_board)
    refute has_element?(view, "#board", "Local")
    refute has_element?(view, "#opportunity-form")
    refute has_element?(view, "#add-opportunity")
    renew(admin, member_capabilities())
    send(view.pid, :refresh_board)
    assert has_element?(view, "#board-summary", "23.00 PLN")
    assert has_element?(view, "#add-opportunity")
    assert has_element?(view, "#board", "Local")
  end

  defp renew(conn, caps) do
    alias EhosContract.Auth.{Session, SignIn, Testing}
    alias SignIn.Sessions
    {:ok, session} = Sessions.fetch(SignIn, Plug.Conn.get_session(conn, Session.session_key()))
    [resource] = Map.keys(session.credentials)
    {:taken, _} = Sessions.take_lease(session, "board", 5000)

    :ok =
      Sessions.renewed(SignIn, session, "board", %{
        refresh_token: session.refresh_token,
        id_token: session.id_token,
        resource: resource,
        token: Testing.credential("member-tim", caps),
        expires_at: DateTime.add(DateTime.utc_now(), 600)
      })
  end
end
