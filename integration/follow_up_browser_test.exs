defmodule CrmWeb.FollowUpBrowserTest do
  use CrmWeb.LiveCase

  alias CrmWeb.ApiCase

  @moduletag timeout: 120_000

  test "a signed-in member recovers a follow-up on the original deal at both widths", %{
    conn: conn
  } do
    port = browser_port()
    company = given("crm.add_company", %{name: "Harbor"}, :company_id)

    deal = fn name ->
      given("crm.create_opportunity", %{name: name, company_id: company}, :opportunity_id)
    end

    renewal = deal.("Renewal")
    other = deal.("Expansion")
    member = signed_in(conn)

    Hammox.stub(CrmWeb.RecordCommandMock, :command, fn
      _, "crm.create_task", %{title: "Refuse " <> _}, _ ->
        {:error, "Creation refused."}

      actor, name, input, key ->
        CrmWeb.ContractCall.command(actor, name, input, key)
    end)

    {output, code} =
      System.cmd("node", ["integration/follow_up_test.js", to_string(port), renewal, other],
        env: [{"MEMBER_SESSION", get(member, "/companies").resp_cookies["_crm_key"].value}],
        stderr_to_stdout: true
      )

    assert code == 0, output
    assert [_, _, _, _] = rows = CrmWeb.ContractCall.rows(member, "crm.list_tasks")
    assert Enum.count(rows, &is_nil(&1.title)) == 2
    assert Enum.all?(rows, &(&1.opportunity_ids == [renewal]))
  end

  for width <- [1280, 390] do
    @width width
    test "API-created follow-ups open by pointer and keyboard at #{width}px", %{conn: conn} do
      token = ApiCase.member("member-tim")
      renewal = given("crm.create_opportunity", %{name: "Renewal"}, :opportunity_id)

      tasks =
        for input <- [%{title: "   "}, %{}, %{title: "Confirm renewal"}] do
          id = ApiCase.create(token, "crm.create_task", input, "task_id")

          ApiCase.accepted(
            ApiCase.command(token, "crm.link_task", %{task_id: id, opportunity_id: renewal})
          )

          row = ApiCase.row(ApiCase.query(token, "crm.find_task", %{task_id: id}))
          assert row["title"] == input[:title]
          assert row["opportunity_ids"] == [renewal]
          id
        end

      session = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

      args = [
        "integration/follow_up_links_test.js",
        to_string(browser_port()),
        to_string(@width),
        renewal | tasks
      ]

      {output, code} =
        System.cmd("node", args, env: [{"MEMBER_SESSION", session}], stderr_to_stdout: true)

      assert code == 0, output
    end
  end

  defp browser_port do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    port
  end
end
