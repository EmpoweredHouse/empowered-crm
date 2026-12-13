Code.require_file("../scripts/design_fixture.exs", __DIR__)

defmodule Crm.DesignFixtureTest do
  use CrmWeb.LiveCase

  alias Crm.DesignFixture
  alias CrmWeb.ContractCall

  test "a second run keeps the same handoff and restricted exchange on just one deal", %{
    conn: conn
  } do
    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    ids = DesignFixture.run(owner, colleague)
    assert_handoff(owner, colleague, ids)

    {[_question, _reply], head} =
      EhosContract.Store.read_query(Crm.Repo, [
        %{types: ["crm.messages.email_imported"], tags: []}
      ])

    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    assert DesignFixture.run(owner, colleague) == ids
    assert EhosContract.Store.read_all(Crm.Repo, head, 1) == []
    assert_handoff(owner, colleague, ids)
  end

  test "unrelated opportunities block capture before the fixture writes anything", %{conn: conn} do
    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    given("crm.create_opportunity", %{name: "Unrelated opportunity"})

    assert_raise Mix.Error, ~r/Unexpected data.*new/, fn ->
      DesignFixture.run(owner, colleague)
    end

    assert rows(owner, "list_companies") == []
  end

  test "an extra deal between runs invalidates the board", %{conn: conn} do
    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    DesignFixture.run(owner, colleague)
    given("crm.create_opportunity", %{name: "Unrelated opportunity"})

    assert_raise Mix.Error, ~r/Unexpected data.*new/, fn ->
      DesignFixture.run(owner, colleague)
    end
  end

  test "a sidebar favorite also invalidates a comparison without changing the event log", %{
    conn: conn
  } do
    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    ids = DesignFixture.run(owner, colleague)
    :ok = Crm.Favorites.add("design-colleague", "opportunity", ids.proposal)

    assert_raise Mix.Error, ~r/Unexpected data.*new/, fn ->
      DesignFixture.run(owner, colleague)
    end
  end

  test "a retry after a refused thread link keeps the original deals, task and mail", %{
    conn: conn
  } do
    restricted = signed_in(conn, "design-owner", without(["crm.link_thread"]))
    colleague = signed_in(conn, "design-colleague")

    assert_raise Mix.Error, ~r/link_thread.*roles/, fn ->
      DesignFixture.run(restricted, colleague)
    end

    assert [proposal, renewal] = rows(colleague, "list_opportunities")
    assert [task] = rows(colleague, "list_tasks")

    {[_question, _reply], head} =
      EhosContract.Store.read_query(Crm.Repo, [
        %{types: ["crm.messages.email_imported"], tags: []}
      ])

    owner = signed_in(conn, "design-owner")
    ids = DesignFixture.run(owner, colleague)

    assert {ids.proposal, ids.renewal, ids.task} ==
             {proposal.opportunity_id, renewal.opportunity_id, task.task_id}

    assert [%{type: "crm.messages.linked"}] = EhosContract.Store.read_all(Crm.Repo, head, 2)
    assert_handoff(owner, colleague, ids)
  end

  test "a retry stops if the owner widened sharing after setup", %{conn: conn} do
    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    ids = DesignFixture.run(owner, colleague)

    assert {:ok, _} =
             ContractCall.command(owner, "crm.configure_mail", %{
               connected_account_id: ids.account,
               visibility: :share_everything,
               contact_policy: :none,
               exclude_non_professional_emails: true,
               exclude_group_emails: true
             })

    assert_raise Mix.Error, ~r/Unexpected data.*new/, fn ->
      DesignFixture.run(owner, colleague)
    end
  end

  test "the proposal's Emails tab shares the subject only with the mailbox owner", %{conn: conn} do
    owner = signed_in(conn, "design-owner")
    colleague = signed_in(conn, "design-colleague")
    ids = DesignFixture.run(owner, colleague)
    path = ~p"/opportunities/#{ids.proposal}"

    {:ok, full, _} = live(owner, path)
    full |> element("#tab-emails") |> render_click()
    assert has_element?(full, "#record-emails", "Hosting region review")

    {:ok, restricted, _} = live(colleague, path)
    restricted |> element("#tab-emails") |> render_click()
    assert has_element?(restricted, "#record-emails", "(no subject shared)")
    refute render(restricted) =~ "Hosting region review"
  end

  defp assert_handoff(owner, colleague, ids) do
    assert Enum.map(rows(owner, "list_companies"), & &1.company_id) == [ids.company]
    deals = rows(owner, "list_opportunities", %{company_id: ids.company})

    assert Enum.map(deals, &{&1.opportunity_id, &1.owner_id}) ==
             [{ids.proposal, "design-owner"}, {ids.renewal, "design-colleague"}]

    refute ids.proposal == ids.renewal

    assert Enum.map(rows(owner, "list_tasks"), & &1.task_id) == [ids.task]
    proposal = %{record_id: ids.proposal}
    renewal = %{record_id: ids.renewal}
    assert [task] = rows(colleague, "tasks_of_record", proposal)

    assert {task.task_id, task.assignee_id, task.due_at, task.opportunity_ids} ==
             {ids.task, "design-colleague", ~U[2027-01-15 09:00:00Z], [ids.proposal]}

    assert rows(colleague, "tasks_of_record", renewal) == []

    assert [account] = rows(owner, "connected_accounts_of_member", %{owner_id: "design-owner"})
    assert {account.connected_account_id, account.mail_visibility} == {ids.account, :metadata}
    assert [thread] = rows(owner, "threads_linked_to_record", proposal)
    assert thread.message_thread_id == ids.thread
    assert rows(owner, "emails_of_record", renewal) == []

    messages = rows(owner, "emails_of_record", proposal)
    assert Enum.map(messages, & &1.direction) == [:outgoing, :incoming]

    for message <- messages do
      assert message.message_thread_id == ids.thread
      assert message.subject not in [nil, ""]
      assert message.text not in [nil, ""]
    end

    assert rows(colleague, "emails_of_record", proposal) ==
             Enum.map(messages, &%{&1 | subject: nil, text: nil})
  end

  defp rows(session, query, params \\ %{}) do
    assert {:ok, result} = ContractCall.query(session, "crm." <> query, params)
    result
  end
end
