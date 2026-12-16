defmodule CrmWeb.CustomValuesBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000
  test "signed-in current, set, history and clear at both widths", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    ids =
      for {k, action, type, label, c} <- [
            {:company, "add_company", "number", "Monthly hours", "{}"},
            {:person, "add_person", "boolean", "Receives updates", "{}"},
            {:opportunity, "create_opportunity", "money", "Monthly rate", ~s|{"currency":"EUR"}|}
          ] do
        given("crm.define_custom_field", %{
          field_id: Ecto.UUID.generate(),
          key: "monthly_input",
          record_kind: k,
          name: label,
          field_type: type,
          constraints: c,
          read_scope: "explicit_grants",
          edit_scope: "explicit_grants"
        })

        given(
          "crm." <> action,
          if(k == :person,
            do: %{name: %{first_name: "Ana", last_name: "Example"}},
            else: %{name: "Orchid Studio"}
          ),
          Crm.CustomValues.id(k)
        )
      end

    session = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/custom_values_test.js", to_string(port) | ids],
        env: [{"VALUE_SESSION", session}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end
