defmodule CrmWeb.TaskBoardBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 150_000

  test "two members move one commitment across all surfaces and recover disconnected edits", %{
    conn: conn
  } do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    company = given("crm.add_company", %{name: "Harbor Studio"}, :company_id)
    person = given("crm.add_person", %{name: %{first_name: "Mira"}}, :person_id)

    deal =
      given(
        "crm.create_opportunity",
        %{name: "Annual renewal", company_id: company},
        :opportunity_id
      )

    id =
      given(
        "crm.create_task",
        %{
          title: "Confirm renewal terms",
          status: :in_progress,
          assignee_id: "ben",
          due_kind: :calendar_day,
          due_at: "2025-12-19T00:00:00Z"
        },
        :task_id
      )

    for link <- [%{company_id: company}, %{person_id: person}, %{opportunity_id: deal}] do
      given("crm.link_task", Map.put(link, :task_id, id))
    end

    given("crm.create_task", %{title: "Schedule kickoff", assignee_id: "ben"})
    given("crm.create_task", %{title: "Send proposal", status: :done})

    sessions =
      for subject <- ["anna", "ben"] do
        cookie = get(signed_in(conn, subject), "/tasks").resp_cookies["_crm_key"].value
        {String.upcase(subject), cookie}
      end

    {output, code} =
      System.cmd(
        "node",
        ["integration/task_board_test.js", to_string(port), id, company, person, deal],
        env: sessions,
        stderr_to_stdout: true
      )

    assert code == 0, output
    events = EhosContract.Store.read_stream(Crm.Repo, EhosContract.Key.stream(:task, [id]))

    moves =
      for e <- events, e.type == "crm.tasks.status_changed", do: {e.actor, e.payload["status"]}

    cycle = [{"actor:anna", "done"}, {"actor:ben", "in_progress"}]
    assert moves == List.flatten(List.duplicate(cycle, 14))
  end
end
