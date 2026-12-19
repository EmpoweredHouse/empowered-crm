defmodule CrmWeb.TaskShortcutsBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000

  test "task keyboard actions follow the rendered page and member permissions", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    for name <- ~w(Alpha Beta Gamma) do
      given("crm.create_task", %{title: name})
    end

    assert %{failing: []} = EhosContract.Testing.drain()

    sessions =
      for {name, grants} <- [
            {"MEMBER", member_capabilities()},
            {"READER", without(~w(crm.create_task crm.change_task_status))}
          ] do
        cookie = get(signed_in(conn, name, grants), "/tasks").resp_cookies["_crm_key"].value
        {name, cookie}
      end

    {output, code} =
      System.cmd("node", ["integration/task_shortcuts_test.js", to_string(port)],
        env: sessions,
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end
