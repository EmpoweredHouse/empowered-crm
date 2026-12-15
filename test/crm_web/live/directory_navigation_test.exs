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
    {:ok, view, _} = live(member, "/people")
    view |> element("#open-person-#{prior}") |> render_click()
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
    {:ok, direct_preview, _} = live(member, "/companies?preview=#{id}")
    refute has_element?(direct_preview, "#directory-next, #directory-previous")
    assert href(direct_preview, "#preview-open") == "/companies/#{id}"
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
    {:ok, view, _} = live(member, "/companies")
    view |> element("#open-company-#{id}") |> render_click()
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

    render_click(detail, "edit")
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
    {:ok, preview, _} = live(member, "/companies")
    preview |> element("#open-company-#{id}") |> render_click()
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
    {:ok, view, _} = live(member, "/companies")
    view |> element("#open-company-#{id}") |> render_click()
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
    {:ok, view, _} = live(member, "/companies")
    view |> element("#open-company-#{id}") |> render_click()
    {:ok, detail, _} = follow(view, member, "#preview-open")
    back = href(detail, "#back")
    assert has_element?(detail, "#directory-next")
    {:ok, second, _} = live(member, "/companies")
    second |> element("#views-new") |> render_click()
    second |> form("#view-save", name: "Changed") |> render_submit()
    render_click(detail, "edit")
    refute has_element?(detail, "#directory-next")
    assert has_element?(detail, "#directory-expired")
    {:ok, paused, _} = live(member, back)
    assert has_element?(paused, "#directory-paused")
    refute has_element?(paused, "#companies")
  end

  for {kind, path, key} <- [{:company, "companies", :company_id}, {:person, "people", :person_id}] do
    @kind kind
    @path path
    @key key

    test "#{kind} keeps the edit on list-only renewal and saves with current grants", %{
      conn: conn
    } do
      member = signed_in(conn)
      id = add(@kind, "First")
      add(@kind, "Second")
      {:ok, list, _} = live(member, "/" <> @path)
      list |> element("#open-#{@kind}-#{id}") |> render_click()
      {:ok, detail, _} = follow(list, member, "#preview-open")
      {:ok, direct, _} = live(member, "/#{@path}/#{id}")
      for view <- [detail, direct], do: render_click(view, "edit")
      renew(member, without(["crm.page_" <> @path]))

      for view <- [detail, direct] do
        send(view.pid, :directory_access)
        assert has_element?(view, "##{@kind}-form")

        refute has_element?(
                 view,
                 "#back, #directory-next, #directory-previous, #directory-expired"
               )

        assert {:ok, state(view).actor} == CrmWeb.ContractCall.actor(member)
      end

      field = if @kind == :company, do: :name, else: :job_title
      detail |> form("##{@kind}-form", %{@kind => %{field => "Saved"}}) |> render_submit()
      assert Map.fetch!(state(detail)[@kind], field) == "Saved"
      refute has_element?(detail, "#back, #directory-next, #directory-expired")
      renew(member, member_capabilities())
      send(direct.pid, :directory_access)
      assert has_element?(direct, "##{@kind}-form")
      assert has_element?(direct, "#back")
      refute has_element?(direct, "#directory-next")
    end

    test "#{kind} refuses an open edit after losing record or edit grants", %{conn: conn} do
      id = add(@kind, "First")

      for grant <- ["crm.find_#{@kind}", "crm.edit_#{@kind}", "crm.list_custom_fields"] do
        member = signed_in(conn)
        {:ok, view, _} = live(member, "/#{@path}/#{id}")
        render_click(view, "edit")
        assert grant in member_capabilities()
        renew(member, without([grant]))
        render_submit(view, "save", %{to_string(@kind) => %{}})
        assert has_element?(view, "#record-tabs", "Record unavailable")
        refute has_element?(view, "#record-title, #back, ##{@kind}-form")
      end
    end

    test "#{kind} denies an identity or scope change even with all grants", %{conn: conn} do
      id = add(@kind, "First")
      scope = %{"crm.find_#{@kind}" => %{to_string(@key) => [id]}}

      for {subject, scopes} <- [{"another-member", %{}}, {"member-tim", scope}] do
        member = signed_in(conn)
        {:ok, view, _} = live(member, "/#{@path}/#{id}")
        render_click(view, "edit")
        renew(member, member_capabilities(), subject, scopes)
        send(view.pid, :directory_access)
        assert has_element?(view, "#record-tabs", "Record unavailable")
        refute has_element?(view, "#record-title, #back, ##{@kind}-form")
      end
    end

    test "#{kind} edits recheck the record without paging until the timer", %{conn: conn} do
      member = signed_in(conn)
      id = add(@kind, "First")
      add(@kind, "Second")
      {:ok, list, _} = live(member, "/" <> @path)
      list |> element("#open-#{@kind}-#{id}") |> render_click()
      {:ok, detail, _} = follow(list, member, "#preview-open")
      parent = self()

      Hammox.stub(CrmWeb.RecordQueryMock, :read, fn actor, name, params ->
        if name == "crm.page_" <> @path, do: send(parent, :paged)
        CrmWeb.RecordQueryImpl.read(actor, name, params)
      end)

      render_click(detail, "edit")

      if @kind == :company do
        detail |> form("#set-icp", qualification: %{value: "true"}) |> render_change()
      end

      assert has_element?(detail, "#directory-next")
      refute_received :paged
      send(detail.pid, :directory_access)
      assert has_element?(detail, "#directory-next")
      assert_received :paged

      EhosContract.Auth.Testing.sign_out(
        get_session(member, EhosContract.Auth.Session.session_key())
      )

      render_click(detail, "cancel")
      refute has_element?(detail, "#directory-next, #record-title, #back")
    end

    test "#{kind} moved across the boundary from Next and then beyond the adjacent page", %{
      conn: conn
    } do
      member = signed_in(conn)
      ids = for i <- 101..152, do: add(@kind, "Row #{i}")
      target = Enum.at(ids, 24)
      {:ok, view, _} = live(member, "/" <> @path)
      view |> element("#open-#{@kind}-#{Enum.at(ids, 23)}") |> render_click()
      view |> element("#directory-next") |> render_click()
      original = href(view, "#preview-open")
      add(@kind, "Earlier")
      check_return(view, target, 2)
      rename(@kind, target, "ZZZ")
      {:ok, moved, _} = live(member, original)
      {:ok, back, _} = follow(moved, member, "#back")
      assert has_element?(back, ~s(##{@path}-results[data-focus="#{Enum.at(ids, 25)}"]))
    end

    test "#{kind} preview recovers after restore and destruction in Trash", %{conn: conn} do
      member = signed_in(conn)

      [a, b, c] =
        for name <- ~w(A B C) do
          id = add(@kind, name)
          given("crm.delete_#{@kind}", %{@key => id})
          id
        end

      {:ok, view, _} = live(member, "/#{@path}?trash=true")
      view |> element("#open-#{@kind}-#{a}") |> render_click()
      view |> element("#directory-next") |> render_click()
      view |> element("#restore-#{b}") |> render_click()
      check_return(view, c, 1)
      view |> element("#open-#{@kind}-#{c}") |> render_click()
      view |> element("#destroy-#{c}") |> render_click()
      check_return(view, a, 1)
    end

    test "#{kind} row preview on page two loses a duplicate match and stays closed on reload", %{
      conn: conn
    } do
      member = signed_in(conn)
      ids = Enum.sort(for _ <- 1..30, do: matching(@kind))
      [id, next | _] = Enum.drop(ids, 26)
      {:ok, view, _} = live(member, "/" <> @path)
      a = state(view)
      {field, value} = if @kind == :company, do: {"icp", "true"}, else: {"job_title", "Designer"}
      filter = %{id: "1", field: field, op: "eq", value: value, currency: ""}
      controls = %{a.controls | filter: filter, dir: "desc"}
      ref = CrmWeb.DirectorySnapshots.put(a.session, a.actor.subject, controls)
      render_patch(view, "/#{@path}?view=" <> ref)
      view |> element("[phx-click='directory:next']") |> render_click()
      view |> element("#open-#{@kind}-#{id}") |> render_click()
      assert has_element?(view, "#preview-open")
      leave_filter(@kind, id)
      check_return(view, next, 2)
      render_click(view, "directory-retry")
      refute has_element?(view, "#preview-open, #directory-paused")
      {:ok, params} = state(view).request
      {:ok, again, _} = live(member, "/#{@path}?" <> URI.encode_query(params))
      assert has_element?(again, ~s(##{@path}-results[data-focus="#{next}"]))
      assert state(again).controls.filter == filter
      assert state(again).controls.dir == "desc"
      refute has_element?(again, "#preview-open")
      {:ok, direct, _} = live(member, "/#{@path}?view=#{ref}&preview=#{id}")
      assert has_element?(direct, "#preview-open")
      refute has_element?(direct, "#directory-next, #directory-previous")
    end
  end

  test "Edit and qualification drafts check access without rebuilding the company table", %{
    conn: conn
  } do
    member = signed_in(conn)
    id = add(:company, "First")
    add(:company, "Second")
    {:ok, view, _} = live(member, "/companies")
    view |> element("#open-company-#{id}") |> render_click()
    {:ok, detail, _} = follow(view, member, "#preview-open")
    {:ok, direct, _} = live(member, "/companies/#{id}")

    [baseline, contextual] =
      for record <- [direct, detail] do
        edit = queries(record, fn -> render_click(record, "edit") end)

        draft =
          queries(record, fn ->
            record |> form("#set-icp", qualification: %{value: "true"}) |> render_change()
          end)

        {edit, draft}
      end

    assert elem(baseline, 0) > 0
    assert elem(baseline, 1) > 0
    assert elem(contextual, 0) <= elem(baseline, 0) + 35
    assert elem(contextual, 1) <= elem(baseline, 1) + 35
    assert has_element?(detail, "#directory-next")
  end

  defp queries(view, fun) do
    counter = :counters.new(1, [])
    ref = make_ref()

    :ok =
      :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.observe/4, {view.pid, counter})

    try do
      fun.()
      :counters.get(counter, 1)
    after
      :telemetry.detach(ref)
    end
  end

  @spec observe(list(), map(), map(), tuple()) :: :ok
  def observe(_, _, _, {pid, counter}) do
    if self() == pid, do: :counters.add(counter, 1, 1)
    :ok
  end

  defp state(view), do: :sys.get_state(view.pid).socket.assigns

  defp check_return(view, id, page) do
    send(view.pid, :directory_access)
    refute has_element?(view, "#directory-paused, #preview-open")
    a = state(view)
    assert a.return_focus == id
    assert a.controls.page == page
    assert {:ok, %{"focus" => _} = params} = a.request
    refute Map.has_key?(params, "preview")
  end

  defp add(:person, name),
    do: given("crm.add_person", %{name: %{first_name: name}, job_title: "Designer"}, :person_id)

  defp add(:company, name), do: given("crm.add_company", %{name: name}, :company_id)

  defp rename(:person, id, name),
    do: given("crm.edit_person", %{person_id: id, name: %{first_name: name}})

  defp rename(:company, id, name), do: given("crm.edit_company", %{company_id: id, name: name})

  defp matching(kind) do
    id = add(kind, "Twin")
    if kind == :company, do: icp(id, true, 0)
    id
  end

  defp leave_filter(:company, id), do: icp(id, false, 1)

  defp leave_filter(:person, id),
    do:
      given("crm.edit_person", %{
        person_id: id,
        name: %{first_name: "Twin"},
        job_title: "Director"
      })

  defp icp(id, value, revision),
    do:
      given("crm.set_company_icp", %{
        company_id: id,
        icp: value,
        expected_revision: revision,
        expected_lifecycle_revision: 0
      })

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

  defp renew(conn, caps, subject \\ "member-tim", scopes \\ %{}) do
    alias EhosContract.Auth.{Session, SignIn, Testing}
    alias SignIn.Sessions
    {:ok, session} = Sessions.fetch(SignIn, Plug.Conn.get_session(conn, Session.session_key()))
    [resource] = Map.keys(session.credentials)
    {:taken, _} = Sessions.take_lease(session, "dir", 5000)

    :ok =
      Sessions.renewed(SignIn, session, "dir", %{
        refresh_token: session.refresh_token,
        id_token: session.id_token,
        resource: resource,
        token: Testing.credential(subject, caps, scopes),
        expires_at: DateTime.add(DateTime.utc_now(), 600)
      })
  end
end
