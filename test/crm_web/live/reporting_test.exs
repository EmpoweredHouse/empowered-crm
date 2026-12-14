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
      assert render_hook(view, "add", %{kind => params}) =~ "three-letter currency"

      assert render_hook(view, "add", %{kind => %{params | key => "broken", "currency" => "PLN"}}) =~
               "three-letter currency"
    end
  end
end
