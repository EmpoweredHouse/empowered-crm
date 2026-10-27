defmodule CrmWeb.DashboardsApiTest do
  use CrmWeb.ApiCase

  setup do
    %{token: member("member-tim")}
  end

  test "a dashboard is created, changed, deleted, restored and destroyed", %{token: token} do
    id = create(token, "crm.create_dashboard", %{title: "Pipeline"}, "dashboard_id")

    assert %{"layout" => %{"widgets" => []}} =
             row(query(token, "crm.find_dashboard", %{dashboard_id: id}))

    widget = %{title: "By stage", kind: "bar", query: "crm.list_opportunities", group_by: "stage"}

    accepted(
      command(token, "crm.edit_dashboard", %{dashboard_id: id, layout: %{widgets: [widget]}})
    )

    assert [%{"dashboard_id" => ^id, "layout" => %{"widgets" => [%{"group_by" => "stage"}]}}] =
             rows(query(token, "crm.list_dashboards", %{}))

    accepted(command(token, "crm.delete_dashboard", %{dashboard_id: id}))
    assert [] = rows(query(token, "crm.list_dashboards", %{}))
    accepted(command(token, "crm.restore_dashboard", %{dashboard_id: id}))
    accepted(command(token, "crm.delete_dashboard", %{dashboard_id: id}))
    accepted(command(token, "crm.destroy_dashboard", %{dashboard_id: id}))
    assert nil == row(query(token, "crm.find_dashboard", %{dashboard_id: id}))
  end

  test "a widget reads only one of the CRM's lists", %{token: token} do
    conn =
      command(
        token,
        "crm.create_dashboard",
        %{
          layout: %{
            widgets: [%{title: "x", kind: "table", query: "crm.connected_accounts_of_member"}]
          }
        },
        Ecto.UUID.generate()
      )

    assert %{"rejected" => "known_lists"} = json_response(conn, 422)
  end
end
