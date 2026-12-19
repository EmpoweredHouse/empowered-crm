defmodule CrmWeb.PaletteBrowserTest do
  # Run alone after building assets with Playwright available to Node.
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a signed-in member searches and returns to a preview", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    id = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
    given("crm.create_task", %{title: "Orchid review"})
    given("crm.create_workflow", %{name: "Review reminders"})
    failures = start_supervised!({Agent, fn -> MapSet.new(~w(Orchid orchid ORCHID Orchi)) end})

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn actor, query, params ->
      if query == "crm.search_tasks" and
           Agent.get_and_update(failures, fn terms ->
             {MapSet.member?(terms, params.term), MapSet.delete(terms, params.term)}
           end) do
        {:error, :not_caught_up}
      else
        CrmWeb.RecordQueryImpl.read(actor, query, params)
      end
    end)

    full = cookie(signed_in(conn))

    limited =
      cookie(
        signed_in(conn, "limited", [
          "crm.add_company",
          "crm.page_tasks",
          "crm.list_tasks",
          "crm.find_task"
        ])
      )

    {output, code} =
      System.cmd("node", ["integration/palette_test.js", to_string(port), id],
        env: [{"FULL_SESSION", full}, {"LIMITED_SESSION", limited}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end

  defp cookie(conn), do: get(conn, "/workflows").resp_cookies["_crm_key"].value
end
