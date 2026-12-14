defmodule CrmWeb.QualificationPanelTest do
  use CrmWeb.LiveCase

  test "independent forms save, reject stale changes and clear known values", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    m = signed_in(conn)
    {:ok, v, _} = live(m, "/companies/#{id}")
    {:ok, other, _} = live(m, "/companies/#{id}")
    assert has_element?(v, "#current-icp", "Unknown")
    v |> form("#set-icp", qualification: %{value: "false"}) |> render_submit()
    assert has_element?(v, "#current-icp", "No")
    other |> form("#set-icp", qualification: %{value: "true"}) |> render_submit()
    assert has_element?(other, "#current-icp", "No")
    assert has_element?(other, "#company-qualification [role=status]", "revision")
    other |> form("#set-employee_count", qualification: %{value: "0"}) |> render_submit()
    assert has_element?(other, "#current-employee_count", "0")
    {:ok, list, _} = live(m, "/companies")
    assert has_element?(list, "#company-#{id}", "No")
    assert has_element?(list, "#company-#{id}", "0")

    for key <- ["icp", "employee_count"] do
      other |> form("#clear-#{key}") |> render_submit()
      assert has_element?(other, "#current-#{key}", "Unknown")
    end

    {:ok, restricted, _} =
      live(
        signed_in(conn, "ben", without(["crm.get_industry_tree", "crm.edit_company"])),
        "/companies/#{id}"
      )

    refute has_element?(restricted, "#current-industry")
    refute has_element?(restricted, "#set-icp")
  end

  test "a revoked session removes open qualification drafts and directory results", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    m = signed_in(conn)
    {:ok, v, _} = live(m, "/companies/#{id}")
    v |> form("#set-employee_count", qualification: %{value: "8191"}) |> render_change()
    assert has_element?(v, "#set-employee_count input[value='8191']")
    {:ok, list, _} = live(m, "/companies")
    EhosContract.Auth.Testing.sign_out(get_session(m, EhosContract.Auth.Session.session_key()))
    send(v.pid, :qualification_check)
    send(list.pid, :directory_access)
    refute has_element?(v, "#company-qualification")
    refute has_element?(list, "#companies")
  end

  test "direct industry view pauses without exposing an operand, resumes on restoration or explicit repair",
       %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)

    given("crm.add_industry", %{name: "Pharmaceutical", tree_id: "directory", expected_version: 0})

    [node] = Crm.Industries.Directory.current().industries
    m = signed_in(conn)
    {:ok, d, _} = live(m, "/companies/#{id}")
    d |> form("#set-industry", qualification: %{value: node.industry_id}) |> render_submit()
    assert has_element?(d, "#current-industry", "Pharmaceutical")
    {:ok, v, _} = live(m, "/companies")
    v |> element("#directory-filter") |> render_click()

    ["rule-" <> key] =
      render(v)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".dir-rule")
      |> LazyHTML.attribute("id")

    v |> form("#directory-editor", filter: %{key => %{field: "industry_id"}}) |> render_change()

    v
    |> form("#directory-editor", filter: %{key => %{value: node.industry_id}})
    |> render_submit()

    assert has_element?(v, "#companies", "North")
    v |> element("#views-new") |> render_click()
    v |> form("#view-save", name: "Shortlist") |> render_submit()
    change(node, "archive", 1)
    {:ok, paused, html} = live(m, "/companies")
    assert has_element?(paused, "#view-repair")
    refute html =~ "Pharmaceutical"
    refute html =~ node.industry_id
    refute has_element?(paused, "#companies")
    {:ok, archived, _} = live(m, "/companies/#{id}")
    assert has_element?(archived, "#current-industry", "(archived)")
    refute has_element?(archived, "#set-industry option[value='#{node.industry_id}']")
    change(node, "restore", 2)
    {:ok, resumed, _} = live(m, "/companies")
    assert has_element?(resumed, "#companies", "North")
    change(node, "archive", 3)
    {:ok, repair, _} = live(m, "/companies")
    repair |> element("#view-confirm") |> render_click()
    assert has_element?(repair, "#companies", "North")
  end

  defp change(node, op, v),
    do:
      given("crm.#{op}_industry", %{
        tree_id: "directory",
        industry_id: node.industry_id,
        expected_version: v
      })
end
