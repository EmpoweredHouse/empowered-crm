defmodule CrmWeb.CustomValuesTest do
  use CrmWeb.LiveCase

  for {k, path, action} <- [
        {"company", "companies", "add_company"},
        {"person", "people", "add_person"},
        {"opportunity", "opportunities", "create_opportunity"}
      ] do
    test "#{k} rejects stale edits, revokes the open panel and restores authorized history", %{
      conn: conn
    } do
      k = unquote(k)
      key = String.to_existing_atom(k <> "_id")
      target = given("crm." <> unquote(action), %{}, key)
      id = Ecto.UUID.generate()

      given("crm.define_custom_field", %{
        field_id: id,
        key: "region",
        record_kind: k,
        name: "Region",
        read_scope: "explicit_grants",
        edit_scope: "explicit_grants",
        constraints: "{}",
        field_type: "text"
      })

      url = "/#{unquote(path)}/#{target}"
      signed = signed_in(conn)
      {:ok, v, _} = live(signed, url)
      assert has_element?(v, "#value-warning", "secrets")
      form = form(v, "#record-values form", custom_value: "Old")

      given("crm.set_#{k}_custom_value", %{
        key => target,
        field_id: id,
        expected_revision: 0,
        expected_field_version: 1,
        expected_lifecycle_revision: 0,
        value_json: ~s|{"type":"text","value":"VisibleCanary"}|
      })

      render_submit(form)
      assert has_element?(v, "[data-current]", "VisibleCanary")

      EhosContract.Auth.Testing.sign_out(
        get_session(signed, EhosContract.Auth.Session.session_key())
      )

      send(v.pid, :value_access)
      refute render(v) =~ "VisibleCanary"

      {:ok, limited, _} =
        live(signed_in(conn, "limited", without(["crm.list_#{k}_custom_values"])), url)

      refute has_element?(limited, "#record-values")
      given("crm.archive_custom_field", %{field_id: id, expected_version: 1})
      {:ok, back, _} = live(signed_in(conn), url)
      refute render(back) =~ "VisibleCanary"
      back |> element("button", "Archived") |> render_click()
      back |> element("#record-values button", "History") |> render_click()
      assert has_element?(back, "[data-history]", "VisibleCanary")
      refute has_element?(back, "#record-values form")
    end
  end
end
