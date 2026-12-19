defmodule CrmWeb.FollowUpBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a signed-in member recovers a follow-up on the original deal at both widths", %{
    conn: conn
  } do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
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
end
