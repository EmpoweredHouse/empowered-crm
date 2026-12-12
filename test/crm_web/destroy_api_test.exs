defmodule CrmWeb.DestroyApiTest do
  use CrmWeb.ApiCase

  alias EhosContract.Actor

  setup do
    %{token: member("member-tim")}
  end

  test "a record destroyed from the trash leaves every query, and every link to it", %{
    token: token
  } do
    company = create(token, "crm.add_company", %{name: "Airbnb"}, "company_id")

    person =
      create(
        token,
        "crm.add_person",
        %{name: %{first_name: "Brian"}, company_id: company},
        "person_id"
      )

    opportunity =
      create(
        token,
        "crm.create_opportunity",
        %{name: "Renewal", company_id: company, point_of_contact_id: person},
        "opportunity_id"
      )

    note = create(token, "crm.create_note", %{title: "Kick-off"}, "note_id")
    accepted(command(token, "crm.link_note", %{note_id: note, company_id: company}))

    conn = command(token, "crm.destroy_company", %{company_id: company}, Ecto.UUID.generate())
    assert %{"rejected" => "only_a_deleted_company"} = json_response(conn, 422)

    accepted(command(token, "crm.delete_company", %{company_id: company}))
    accepted(command(token, "crm.destroy_company", %{company_id: company}))

    assert nil == row(query(token, "crm.find_company", %{company_id: company}))
    assert [] = rows(query(token, "crm.list_companies", %{in_trash: true}))
    assert %{"company_id" => nil} = row(query(token, "crm.find_person", %{person_id: person}))

    assert %{"company_id" => nil, "point_of_contact_id" => ^person} =
             row(query(token, "crm.find_opportunity", %{opportunity_id: opportunity}))

    assert %{"company_ids" => []} = row(query(token, "crm.find_note", %{note_id: note}))

    conn = command(token, "crm.restore_company", %{company_id: company}, Ecto.UUID.generate())
    assert %{"rejected" => "only_a_deleted_company"} = json_response(conn, 422)
  end

  test "a person destroyed for good is erased", %{token: token} do
    person =
      create(
        token,
        "crm.add_person",
        %{name: %{first_name: "Brian"}, emails: %{primary_email: "brian@airbnb.com"}},
        "person_id"
      )

    accepted(command(token, "crm.delete_person", %{person_id: person}))
    accepted(command(token, "crm.destroy_person", %{person_id: person}))
    assert %{failing: []} = EhosContract.Testing.drain()

    assert nil == row(query(token, "crm.find_person", %{person_id: person}))

    assert {:ok, :already_erased} =
             EhosContract.erase(:person, person, actor: Actor.credential("member-tim", []))

    # Their email is free for someone else.
    create(token, "crm.add_person", %{emails: %{primary_email: "brian@airbnb.com"}}, "person_id")
  end

  test "a record left in the trash for 30 days is destroyed, and one restored is not", %{
    token: token
  } do
    left = create(token, "crm.add_company", %{name: "Left"}, "company_id")
    restored = create(token, "crm.add_company", %{name: "Restored"}, "company_id")
    accepted(command(token, "crm.delete_company", %{company_id: left}))
    accepted(command(token, "crm.delete_company", %{company_id: restored}))
    assert %{failing: []} = EhosContract.Testing.drain()

    accepted(command(token, "crm.restore_company", %{company_id: restored}))
    assert %{failing: []} = EhosContract.Testing.drain()

    EhosContract.Clock.at(DateTime.add(DateTime.utc_now(), 29, :day), fn ->
      assert %{failing: []} = EhosContract.Testing.drain()
    end)

    assert %{"company_id" => ^left} = row(query(token, "crm.find_company", %{company_id: left}))

    EhosContract.Clock.at(DateTime.add(DateTime.utc_now(), 31, :day), fn ->
      assert %{failing: []} = EhosContract.Testing.drain()
    end)

    assert nil == row(query(token, "crm.find_company", %{company_id: left}))

    assert %{"name" => "Restored"} =
             row(query(token, "crm.find_company", %{company_id: restored}))
  end
end
