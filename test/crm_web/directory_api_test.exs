defmodule CrmWeb.DirectoryApiTest do
  use CrmWeb.ApiCase

  setup do
    %{token: member("member-tim")}
  end

  test "a company is added, changed, given an owner, deleted and restored", %{token: token} do
    id =
      create(
        token,
        "crm.add_company",
        %{name: "Airbnb", domain_name: %{primary_link_url: "https://www.airbnb.com"}},
        "company_id"
      )

    accepted(
      command(token, "crm.edit_company", %{
        company_id: id,
        name: "Airbnb, Inc.",
        domain_name: %{primary_link_url: "https://airbnb.com"},
        annual_revenue: %{amount_micros: 1_000_000, currency_code: "USD"}
      })
    )

    accepted(
      command(token, "crm.assign_account_owner", %{company_id: id, account_owner_id: "member-tim"})
    )

    assert %{"name" => "Airbnb, Inc.", "account_owner_id" => "member-tim"} =
             row(query(token, "crm.find_company", %{company_id: id}))

    accepted(command(token, "crm.delete_company", %{company_id: id}))
    assert [] = rows(query(token, "crm.list_companies", %{}))
    assert [%{"company_id" => ^id}] = rows(query(token, "crm.list_companies", %{in_trash: true}))

    accepted(command(token, "crm.restore_company", %{company_id: id}))
    assert [%{"company_id" => ^id}] = rows(query(token, "crm.list_companies", %{}))
  end

  test "a second company is refused the domain of the first", %{token: token} do
    create(
      token,
      "crm.add_company",
      %{domain_name: %{primary_link_url: "airbnb.com"}},
      "company_id"
    )

    conn =
      command(
        token,
        "crm.add_company",
        %{domain_name: %{primary_link_url: "https://www.AIRBNB.com/about"}},
        Ecto.UUID.generate()
      )

    assert %{"rejected" => "one_company_per_domain"} = json_response(conn, 422)
  end

  test "a currency is named by its ISO code", %{token: token} do
    conn =
      command(
        token,
        "crm.add_company",
        %{annual_revenue: %{amount_micros: 1, currency_code: "usd"}},
        Ecto.UUID.generate()
      )

    assert %{"invalid" => _} = json_response(conn, 422)
  end

  test "a person is added, changed, moved, deleted and restored", %{token: token} do
    company = create(token, "crm.add_company", %{name: "Airbnb"}, "company_id")

    id =
      create(
        token,
        "crm.add_person",
        %{
          name: %{first_name: "Brian", last_name: "Chesky"},
          emails: %{primary_email: "brian@airbnb.com"}
        },
        "person_id"
      )

    accepted(
      command(token, "crm.edit_person", %{
        person_id: id,
        name: %{first_name: "Brian", last_name: "Chesky"},
        emails: %{primary_email: "brian@airbnb.com"},
        job_title: "CEO"
      })
    )

    accepted(command(token, "crm.move_person_to_company", %{person_id: id, company_id: company}))

    assert [%{"person_id" => ^id, "job_title" => "CEO"}] =
             rows(query(token, "crm.list_people", %{company_id: company}))

    accepted(command(token, "crm.delete_person", %{person_id: id}))
    assert %{"deleted_at" => deleted} = row(query(token, "crm.find_person", %{person_id: id}))
    assert deleted

    accepted(command(token, "crm.restore_person", %{person_id: id}))
    assert %{"deleted_at" => nil} = row(query(token, "crm.find_person", %{person_id: id}))
  end

  test "a second person is refused the primary email of the first", %{token: token} do
    create(token, "crm.add_person", %{emails: %{primary_email: "brian@airbnb.com"}}, "person_id")

    conn =
      command(
        token,
        "crm.add_person",
        %{emails: %{primary_email: " Brian@Airbnb.com"}},
        Ecto.UUID.generate()
      )

    assert %{"rejected" => "one_person_per_email"} = json_response(conn, 422)
  end

  test "erasing a person leaves no detail of them", %{token: token} do
    id =
      create(
        token,
        "crm.add_person",
        %{name: %{first_name: "Brian"}, emails: %{primary_email: "brian@airbnb.com"}},
        "person_id"
      )

    assert {:ok, :erased} =
             EhOsContract.erase(:person, id, actor: EhOsContract.Actor.system(:mail_sync))

    assert %{"person_id" => ^id, "name" => nil, "emails" => nil} =
             row(query(token, "crm.find_person", %{person_id: id}))

    conn = command(token, "crm.edit_person", %{person_id: id, job_title: "CEO"})
    assert conn.status == 410, conn.resp_body
  end
end
