defmodule CrmWeb.TaskAssignmentBrowserTest do
  use CrmWeb.LiveCase

  alias CrmWeb.{RecordQueryImpl, RecordQueryMock}

  setup %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    id = given("crm.create_task", %{title: "Review delivery", assignee_id: "ana"}, :task_id)
    cookie = get(signed_in(conn, "tim"), "/tasks").resp_cookies["_crm_key"].value

    ben = get(signed_in(conn, "ben"), "/tasks").resp_cookies["_crm_key"].value
    %{port: port, id: id, cookie: cookie, ben: ben}
  end

  test "a second deliberate click assigns the task after Ben intervenes", %{id: id} = context do
    # Ben acts after Tim's command commits but before the task detail reads it back.
    Hammox.stub(RecordQueryMock, :read, fn actor, name, params ->
      if name == "crm.find_task" and params.task_id == id and length(events(id)) == 2 do
        given_as("ben", "crm.assign_task", %{task_id: id, assignee_id: "ben"})
      end

      RecordQueryImpl.read(actor, name, params)
    end)

    check(context, "race", 3)
  end

  test "retry after a lost reply confirms the original assignment and preserves Ben", context do
    check(context, "retry", 2)
  end

  test "an unresolved clear survives another reconnect without clearing Ben", context do
    check(context, "clear", 2)
  end

  for choice <- ["self", "clear"] do
    test "lost recovery reply preserves the original #{choice} assignment", context do
      check(context, "interrupt-" <> unquote(choice), 2)
    end
  end

  test "an unsent assignment waits for explicit retry after navigation", context do
    check(context, "unsent", 1)
  end

  test "dismissal permits a fresh action and double clicks append once", context do
    check(context, "dismiss", 4)
  end

  defp check(context, scenario, expected) do
    {output, status} =
      System.cmd(
        "node",
        ["integration/task_assignment_test.js", to_string(context.port), context.id, scenario],
        env: [{"FULL_SESSION", context.cookie}, {"BEN_SESSION", context.ben}],
        stderr_to_stdout: true
      )

    count = length(events(context.id)) - 1
    assert status == 0, "#{scenario} assignment events=#{count}\n#{output}"
    assert count == expected
  end

  defp events(id),
    do: EhosContract.Store.read_stream(Crm.Repo, EhosContract.Key.stream(:task, [id]))
end
