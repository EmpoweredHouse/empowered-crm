defmodule CrmWeb.ApiTest do
  use CrmWeb.ApiCase

  test "a call without a credential is refused", %{conn: conn} do
    assert %{status: 401} = post(conn, "/api/commands/crm.add_company", %{})
    assert %{status: 401} = get(conn, "/api/queries/crm.list_companies")
  end
end
