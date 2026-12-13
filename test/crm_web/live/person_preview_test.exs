defmodule CrmWeb.PersonPreviewTest do
  use CrmWeb.LiveCase
  alias CrmWeb.{RecordQueryImpl, RecordQueryMock}

  setup do
    company = given("crm.add_company", %{name: "North Studio"}, :company_id)

    [a, b] =
      for first <- ["Lee", "Sam"] do
        id =
          given("crm.add_person", %{company_id: company, name: %{first_name: first}}, :person_id)

        given("crm.create_opportunity", %{
          name: first <> " deal",
          company_id: company,
          point_of_contact_id: id
        })

        id
      end

    given("crm.create_opportunity", %{name: "Company deal", company_id: company})
    given_as("member-mira", "crm.claim_person_ownership", %{person_id: a})
    %{a: a, b: b}
  end

  test "switching contacts replaces role, ownership and links, then sign-out clears all", %{
    conn: conn,
    a: a,
    b: b
  } do
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/people")
    assert has_element?(v, "#person-#{a}", "member-mira")
    assert has_element?(v, "#person-#{b}", "Unassigned")
    assert has_element?(v, "#person-#{a}", "Unavailable")

    for {id, owner, deal, other} <- [
          {a, "member-mira", "Lee deal", "Sam deal"},
          {b, "Unassigned", "Sam deal", "Lee deal"}
        ] do
      render_patch(v, "/people?preview=#{id}")
      panel = v |> element("#person-preview") |> render()

      for text <- [owner, deal, "North Studio", "Point of contact", "Last contact"],
          do: assert(panel =~ text)

      refute panel =~ other
      refute panel =~ "Company deal"
    end

    EhosContract.Auth.Testing.sign_out(
      get_session(member, EhosContract.Auth.Session.session_key())
    )

    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    for text <- ["member-mira", "North Studio", "Sam deal"], do: refute(render(v) =~ text)
  end

  test "missing secondary grants never imply unassigned or no deals", %{conn: conn, a: a} do
    member =
      signed_in(
        conn,
        "reader",
        without(
          ~w(crm.find_person_ownership crm.last_contacts crm.find_opportunity crm.find_company)
        )
      )

    {:ok, v, html} = live(member, "/people?preview=#{a}")
    assert has_element?(v, "#person-preview", "Unavailable")

    for text <- ["member-mira", "Unassigned", "North Studio", "Lee deal", "No opportunities"],
        do: refute(html =~ text)
  end

  test "retry discards old deals on failure and reads current relationships on recovery", %{
    conn: conn,
    a: a
  } do
    {:ok, v, _} = live(signed_in(conn), "/people?preview=#{a}")
    assert has_element?(v, "#person-preview", "Lee deal")

    Hammox.stub(RecordQueryMock, :read, fn
      _, "crm.opportunities_of_person", _ -> {:error, :not_caught_up}
      actor, name, params -> RecordQueryImpl.read(actor, name, params)
    end)

    render_click(v, "directory-retry", %{})
    refute render(v) =~ "Lee deal"
    Hammox.stub_with(RecordQueryMock, RecordQueryImpl)
    v |> element("#person-retry") |> render_click()
    assert has_element?(v, "#person-preview", "Lee deal")
  end

  test "one viewer batch covers only the page and the independently selected person", %{
    conn: conn,
    a: a,
    b: b
  } do
    for i <- 1..26 do
      given("crm.add_person", %{name: %{first_name: "New", last_name: "Person #{i}"}})
    end

    member = signed_in(conn, "reader")
    {:ok, v, _} = live(member, "/people")
    parent = self()

    Hammox.stub(RecordQueryMock, :read, fn
      %{subject: "reader"}, "crm.last_contacts", %{kind: :person, record_ids: ids} ->
        send(parent, {:batch, ids})

        {:ok,
         for(
           id <- ids,
           do: %{record_id: id, last_contact_at: ~U[2026-01-03 04:05:00Z], freshness: :stale}
         )}

      actor, "crm.find_person_ownership" = name, %{person_id: key} = params ->
        send(parent, {:owner, key})
        RecordQueryImpl.read(actor, name, params)

      actor, name, params ->
        RecordQueryImpl.read(actor, name, params)
    end)

    render_patch(v, "/people?preview=#{b}")
    assert_receive {:batch, ids}
    refute_receive {:batch, _}, 0
    assert length(ids) in 25..26
    assert b in ids

    for id <- ids do
      assert_receive {:owner, ^id}
      assert id == b or has_element?(v, "#person-#{id}")
    end

    refute_receive {:owner, _}, 0
    assert has_element?(v, "#person-preview", "2026-01-03 04:05 UTC")
    assert has_element?(v, "#person-preview", "Stale")
    render_patch(v, "/people?preview=#{a}")
    assert_receive {:batch, [^a | _]}
  end

  test "opportunity paging is local to the person and never changes directory membership", %{
    conn: conn,
    a: a,
    b: b
  } do
    for i <- 1..25, do: given("crm.create_opportunity", %{name: "A#{i}", point_of_contact_id: a})
    {:ok, v, _} = live(signed_in(conn), "/people?preview=#{a}")
    refute has_element?(v, "#person-preview", "Lee deal")
    v |> element("#person-preview button", "Next") |> render_click()
    assert has_element?(v, "#person-preview", "Lee deal")
    render_patch(v, "/people?preview=#{b}")
    assert has_element?(v, "#person-preview", "Sam deal")
    for id <- [a, b], do: assert(has_element?(v, "#person-#{id}"))
  end
end
