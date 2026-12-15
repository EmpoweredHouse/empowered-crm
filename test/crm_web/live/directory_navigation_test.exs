defmodule CrmWeb.DirectoryNavigationTest do
  use CrmWeb.LiveCase

  test "previous and next cross a page boundary and removing the final person restores page one",
       %{conn: conn} do
    member = signed_in(conn)

    ids =
      Enum.sort(
        for _ <- 1..26, do: given("crm.add_person", %{name: %{first_name: "Same"}}, :person_id)
      )

    last = List.last(ids)
    prior = Enum.at(ids, 24)
    {:ok, view, _} = live(member, "/people?preview=#{prior}")
    view |> element("#directory-next") |> render_click()
    assert has_element?(view, "#open-person-#{last}")
    refute has_element?(view, "#directory-next")
    {:ok, detail, _} = follow(view, member, "#preview-open")
    assert has_element?(detail, ~s(#directory-previous[href^="/people/#{prior}?"]))
    detail |> element("#delete-person") |> render_click()
    {:ok, back, _} = follow(detail, member, "#back")
    assert has_element?(back, ~s(#people-results[data-focus="#{prior}"]))
    assert has_element?(back, "nav[aria-label='Directory pages']", "Page 1")
    refute has_element?(back, "#person-preview")
  end

  test "an empty return focuses the heading while a direct link has no list neighbors", %{
    conn: conn
  } do
    member = signed_in(conn)
    id = given("crm.add_company", %{name: "Single"}, :company_id)
    given("crm.add_company", %{name: "Other"})
    {:ok, direct, _} = live(member, "/companies/#{id}")
    refute has_element?(direct, "#directory-previous")
    refute has_element?(direct, "#directory-next")
    {:ok, view, _} = live(member, "/companies")
    view |> form("#companies-toolbar-search", q: "Single") |> render_change()
    render_patch(view, assert_patch(view) <> "&preview=#{id}")
    {:ok, detail, _} = follow(view, member, "#preview-open")
    detail |> element("#delete-company") |> render_click()
    {:ok, back, _} = follow(detail, member, "#back")
    assert has_element?(back, "#companies-results[data-focus=heading]")
    assert has_element?(back, "#companies-empty")
    assert has_element?(back, "#companies-toolbar-search input[value=Single]")
  end

  test "a detail reference requires both the original session and exact record", %{conn: conn} do
    member = signed_in(conn)
    id = given("crm.add_company", %{name: "Alpha"}, :company_id)
    other = given("crm.add_company", %{name: "Beta"}, :company_id)
    {:ok, view, _} = live(member, "/companies?preview=#{id}")
    path = href(view, "#preview-open")
    refute path =~ "Alpha"
    query = URI.parse(path).query

    for {who, url} <- [
          {signed_in(conn), path},
          {member, "/companies/#{other}?#{query}"},
          {member, path <> "&" <> query},
          {member, path <> "&preview=#{id}"},
          {member, path <> "&x[0]=1"},
          {member, path <> "&" <> String.duplicate("x", 513)}
        ] do
      {:ok, detail, _} = live(who, url)
      assert has_element?(detail, "#directory-expired")
      refute has_element?(detail, "#back")
      refute has_element?(detail, "#directory-next")
      assert has_element?(detail, "#record-title")
    end

    {:ok, detail, _} = live(member, path)
    assert has_element?(detail, "#directory-next")
    back = href(detail, "#back")

    for _ <- 1..129 do
      a = :sys.get_state(view.pid).socket.assigns
      CrmWeb.DirectorySnapshots.put(a.session, a.actor.subject, a.controls)
    end

    send(detail.pid, :directory_access)
    assert has_element?(detail, "#directory-expired")
    detail |> element("#directory-expired button") |> render_click()
    refute has_element?(detail, "#directory-next")
    {:ok, paused, _} = live(member, back)
    assert has_element?(paused, "#directory-paused")
  end

  test "a standalone find has no list controls and losing the session removes record content", %{
    conn: conn
  } do
    id = given("crm.add_company", %{name: "Private"}, :company_id)
    limited = signed_in(conn, "reader", ["crm.find_company"])
    {:ok, direct, _} = live(limited, "/companies/#{id}")
    assert has_element?(direct, "#record-title", "Private")
    refute has_element?(direct, "#back")
    refute has_element?(direct, "#company-people-section")
    refute has_element?(direct, "#company-opportunities-section")
    member = signed_in(conn)
    {:ok, preview, _} = live(member, "/companies?preview=#{id}")
    {:ok, detail, _} = live(member, href(preview, "#preview-open"))

    EhosContract.Auth.Testing.sign_out(
      get_session(member, EhosContract.Auth.Session.session_key())
    )

    send(detail.pid, :directory_access)
    send(preview.pid, :directory_access)
    refute render(detail) =~ "Private"
    refute has_element?(detail, "#back")
    refute has_element?(preview, "#company-preview")
  end

  test "same-page preview steps preserve checkboxes and grouping but full return clears both", %{
    conn: conn
  } do
    member = signed_in(conn)
    first = given("crm.add_company", %{name: "A"}, :company_id)
    given("crm.add_company", %{name: "B"})
    {:ok, view, _} = live(member, "/companies")
    view |> form("#company-group", dimension: "owner") |> render_change()
    view |> element("#select-#{first}") |> render_click()
    view |> element("#open-company-#{first}") |> render_click()
    view |> element("#directory-next") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 1 of 2")
    assert has_element?(view, "#company-group option[value=owner][selected]")
    {:ok, detail, _} = follow(view, member, "#preview-open")
    {:ok, back, _} = follow(detail, member, "#back")
    assert has_element?(back, "#company-selection", "Selected 0 of 2")
    refute has_element?(back, "#company-group option[value=owner][selected]")
  end

  test "retrying a confirmed assessment and returning never applies the change twice", %{
    conn: conn
  } do
    member = signed_in(conn)
    id = given("crm.add_company", %{name: "Review"}, :company_id)
    {:ok, view, _} = live(member, "/companies?preview=#{id}")
    {:ok, detail, _} = follow(view, member, "#preview-open")

    [submission] =
      detail
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#set-icp input[type=hidden][name='qualification[submission]']")
      |> LazyHTML.attribute("value")

    for _ <- 1..2 do
      render_submit(detail, "save-qualification", %{
        "qualification" => %{"submission" => submission, "value" => "true"}
      })

      assert has_element?(detail, "#current-icp", "Yes")
      assert has_element?(detail, "#company-qualification [role=status]", "Qualification saved")
    end

    {:ok, back, _} = follow(detail, member, "#back")
    assert has_element?(back, ~s(#companies-results[data-focus="#{id}"]))

    assert {:ok, [%{icp: true, icp_revision: 1}]} =
             CrmWeb.ContractCall.query(member, "crm.list_company_qualifications", %{
               record_ids: id
             })
  end

  test "a changed private collection cannot restore earlier neighbors or widen the list", %{
    conn: conn
  } do
    member = signed_in(conn)
    id = given("crm.add_company", %{name: "Alpha"}, :company_id)
    given("crm.add_company", %{name: "Beta"})
    {:ok, view, _} = live(member, "/companies?preview=#{id}")
    {:ok, detail, _} = follow(view, member, "#preview-open")
    back = href(detail, "#back")
    assert has_element?(detail, "#directory-next")
    {:ok, second, _} = live(member, "/companies")
    second |> element("#views-new") |> render_click()
    second |> form("#view-save", name: "Changed") |> render_submit()
    send(detail.pid, :directory_access)
    refute has_element?(detail, "#directory-next")
    assert has_element?(detail, "#directory-expired")
    {:ok, paused, _} = live(member, back)
    assert has_element?(paused, "#directory-paused")
    refute has_element?(paused, "#companies")
  end

  defp href(view, selector) do
    [path] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("href")

    path
  end

  defp follow(view, member, selector),
    do: view |> element(selector) |> render_click() |> follow_redirect(member)
end
