defmodule CrmWeb.PrivateViewsBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a signed-in member saves and reopens private views on desktop and mobile", %{conn: conn} do
    run_browser(conn, "views")
  end

  test "temporary defaults preserve unreadable collections", %{conn: conn} do
    for {path, kind} <- [{"/companies", :company}, {"/people", :person}] do
      {:ok, view, _} = live(signed_in(conn), path)
      view |> element("#views-new") |> render_click()
      view |> form("#view-save", name: "Shortlist") |> render_submit()

      sealed =
        if kind == :company,
          do: Crm.UnreadableViews.future("member-tim", kind),
          else: %{"broken" => true}

      Crm.UnreadableViews.replace("member-tim", kind, sealed)
    end

    before = collections()
    run_browser(conn, "recovery")
    assert collections() == before
  end

  defp collections,
    do: for(kind <- [:company, :person], do: Crm.UnreadableViews.row("member-tim", kind))

  defp run_browser(conn, scenario) do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    id = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
    given("crm.add_company", %{name: "Harbor Works"})
    given("crm.add_person", %{name: %{first_name: "Mira"}, company_id: id})
    given("crm.add_person", %{name: %{first_name: "Eli"}})

    limited =
      get(signed_in(conn, "member-tim", without(["crm.page_companies"])), "/people").resp_cookies[
        "_crm_key"
      ].value

    cookie = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/private_views_test.js", to_string(port), scenario],
        env: [{"FULL_SESSION", cookie}, {"LIMITED_SESSION", limited}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end
