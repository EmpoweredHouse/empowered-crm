defmodule CrmWeb.CompanyTableTest do
  use CrmWeb.LiveCase
  alias CrmWeb.ContractCall

  test "only an explicit active employee appears, and transfer or trash clears the selection", %{
    conn: conn
  } do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    other = given("crm.add_company", %{name: "South"}, :company_id)

    person =
      given(
        "crm.add_person",
        %{company_id: id, name: %{first_name: "Mira", last_name: "Park"}},
        :person_id
      )

    signed = signed_in(conn)
    {:ok, view, _} = live(signed, "/companies")
    assert has_element?(view, "#company-#{id}", "Unassigned")
    refute has_element?(view, "#companies", "Mira")
    select_contact(signed, id, person)
    send(view.pid, :directory_access)
    assert has_element?(view, "#company-#{id}", "Mira Park")
    {:ok, denied, _} = live(signed_in(conn, "reader", without(["crm.list_people"])), "/companies")
    refute has_element?(denied, "th", "Main contact")
    refute render(denied) =~ "Mira Park"
    given("crm.move_person_to_company", %{person_id: person, company_id: other})
    send(view.pid, :directory_access)
    refute has_element?(view, "#companies", "Mira Park")
    select_contact(signed, other, person)
    given("crm.delete_company", %{company_id: other})
    view |> element("#companies-toolbar-trash") |> render_click()
    refute has_element?(view, "th", "Main contact")
    given("crm.restore_company", %{company_id: other})
    view |> element("#companies-toolbar-trash") |> render_click()
    assert has_element?(view, "#company-#{other}", "Unassigned")
    refute has_element?(view, "#companies", "Mira Park")
  end

  test "false and missing are separate groups, and zero and mixed currencies survive", %{
    conn: conn
  } do
    a =
      given(
        "crm.add_company",
        %{name: "A", annual_revenue: %{currency_code: "EUR", amount_micros: 0}},
        :company_id
      )

    b =
      given(
        "crm.add_company",
        %{name: "B", annual_revenue: %{currency_code: "USD", amount_micros: 1_000_000}},
        :company_id
      )

    given("crm.add_company", %{name: "C"})

    given("crm.set_company_icp", %{
      company_id: a,
      icp: false,
      expected_revision: 0,
      expected_lifecycle_revision: 0
    })

    given("crm.set_company_employee_count", %{
      company_id: b,
      employee_count: 0,
      expected_revision: 0,
      expected_lifecycle_revision: 0
    })

    {:ok, view, _} = live(signed_in(conn), "/companies")
    view |> form("#company-group", dimension: "icp") |> render_change()
    assert has_element?(view, "#companies th", "ICP · No")
    assert has_element?(view, "#companies th", "ICP · Unknown")
    assert has_element?(view, "#companies th:first-child", "0.00 EUR")
    assert has_element?(view, "#company-#{b} td", ~r/^0$/)
    assert has_element?(view, "#company-footer", "2 known · 1 unknown")
    assert has_element?(view, "#company-footer", "1.00 USD")
    assert has_element?(view, "#company-footer", "0.00 EUR")
    view |> form("#companies-toolbar-search", q: "Nothing") |> render_change()
    assert has_element?(view, "#company-footer", "0 companies")
    refute has_element?(view, "#companies")
    view |> element("#directory-fields") |> render_click()
    view |> element("#column-revenue") |> render_click()
    refute has_element?(view, "#company-footer")
  end

  test "a changed page rejects stale clicks even without aggregate access", %{conn: conn} do
    id = given("crm.add_company", %{name: "A"}, :company_id)
    given("crm.add_company", %{name: "B"})

    {:ok, view, _} =
      live(signed_in(conn, "reader", without(["crm.company_directory_totals"])), "/companies")

    refute has_element?(view, "#company-footer")
    view |> element("#select-#{id}") |> render_click()
    assert has_element?(view, "#company-select-page[aria-checked=mixed]")
    refute has_element?(view, "#company-preview")
    generation = state(view).selection.generation
    render_click(view, "company-select", %{"generation" => generation, "id" => "foreign"})
    assert state(view).selection.selected == MapSet.new([id])
    given("crm.add_company", %{name: "C"})
    render_click(view, "company-select", %{"generation" => generation, "id" => "all"})
    assert has_element?(view, "#company-selection", "Selected 0 of 3")
    render_click(view, "company-select", %{"generation" => generation, "id" => id})
    assert has_element?(view, "#company-selection", "Selected 0 of 3")
    view |> element("#company-select-page") |> render_click()
    given("crm.delete_company", %{company_id: id})
    send(view.pid, :directory_access)
    assert has_element?(view, "#company-selection", "Selected 0 of 2")
    view |> element("#company-select-page") |> render_click()
    view |> form("#companies-toolbar-search", q: "B") |> render_change()
    assert has_element?(view, "#company-selection", "Selected 0 of 1")
  end

  test "owner headings show readable labels and exact IDs even without a matching peer", %{
    conn: conn
  } do
    owners = [
      {"Owner Same ", "Owner Same", ~S|Owner Same\u0020|},
      {" Owner Same", "Owner Same", ~S|\u0020Owner Same|},
      {"Owner  Same", "Owner Same", ~S|Owner\u0020\u0020Same|},
      {"Owner\tSame", "Owner Same", ~S|Owner\tSame|},
      {"Owner\nSame", "Owner Same", ~S|Owner\nSame|},
      {"Owner\u00A0Same", "Owner Same", ~S|Owner\u00A0Same|},
      {"Owner\u3000Same", "Owner Same", ~S|Owner\u3000Same|},
      {"Owner Same\u200B", "Owner Same", ~S|Owner Same\u200B|},
      {"Owner\u200DSame", "OwnerSame", ~S|Owner\u200DSame|},
      {"Owner Same\u00A0", "Owner Same", ~S|Owner Same\u00A0|},
      {"Hidden\u007F", "Hidden", ~S|Hidden\u007F|},
      {"Solo\uFEFF", "Solo", ~S|Solo\uFEFF|},
      {" ", "Blank owner ID", ~S|\u0020|},
      {~S|Solo\uFEFF|, ~S|Solo\uFEFF|, ~S|Solo\\uFEFF|},
      {~S|Owner\tSame|, ~S|Owner\tSame|, ~S|Owner\\tSame|}
    ]

    for {{owner, _, _}, n} <- Enum.with_index(owners) do
      given("crm.add_company", %{name: "Firm #{n}", account_owner_id: owner})
    end

    given("crm.add_company", %{name: "Plain", account_owner_id: "Owner Same"})
    given("crm.add_company", %{name: "Normal", account_owner_id: "Jo Smith"})
    given("crm.add_company", %{name: "None"})
    {:ok, view, _} = live(signed_in(conn), "/companies")
    view |> form("#company-group", dimension: "owner") |> render_change()

    headings =
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#companies th")
      |> Enum.map(fn th ->
        label =
          th |> LazyHTML.query("strong") |> LazyHTML.text() |> String.split() |> Enum.join(" ")

        hint = th |> LazyHTML.query("strong + span") |> LazyHTML.text()
        {label, hint}
      end)

    assert {"Account owner · Owner Same", "1 on this page"} in headings
    assert {"Account owner · Jo Smith", "1 on this page"} in headings
    assert {"Account owner · Unassigned", "1 on this page"} in headings

    for {_, label, escaped} <- owners do
      assert {"Account owner · #{label}", ~s|(ID "#{escaped}")|} in headings
    end
  end

  test "owner ID hints round-trip as visible ASCII with the plain owner on another page", %{
    conn: conn
  } do
    suffixes = [
      0xE0100,
      0x180B,
      0x115F,
      0x1160,
      0x3164,
      0xFFA0,
      0x17B4,
      0x17B5,
      0x2800,
      0x0301,
      0x202E,
      0x1F600,
      0x10FFFD,
      0x0085,
      0x001F,
      0x200B,
      0x00A0,
      0x3000
    ]

    owners =
      Enum.map(suffixes, &"Owner Same#{<<&1::utf8>>}") ++
        [
          "Blank owner ID",
          "Unassigned",
          "   ",
          ~S|Owner Same\u180B|,
          ~S|Owner Same (ID "Owner Same\u180B")|,
          "Łukasz",
          ~S|A "B"  C\D|
        ]

    for {id, n} <- Enum.with_index(owners) do
      given("crm.add_company", %{
        name: "Firm #{String.pad_leading(to_string(n), 2, "0")}",
        account_owner_id: id
      })
    end

    given("crm.add_company", %{name: "Last", account_owner_id: "Owner Same"})
    {:ok, view, _} = live(signed_in(conn), "/companies")
    view |> form("#company-group", dimension: "owner") |> render_change()

    decoded =
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#companies th strong + span")
      |> Enum.map(fn span ->
        hint = LazyHTML.text(span)
        assert hint =~ ~r/\A\(ID "[\x20-\x7E]*"\)\z/
        refute hint =~ "  "
        hint |> String.slice(4..-2//1) |> Jason.decode!()
      end)

    assert decoded == owners
    view |> element("[phx-click='directory:next']") |> render_click()
    assert has_element?(view, "#companies th strong", "Account owner · Owner Same")
    assert has_element?(view, "#companies th strong + span", "1 on this page")
  end

  test "identical owner labels do not merge groups or attach the wrong coverage", %{conn: conn} do
    given("crm.add_company", %{
      name: "A",
      account_owner_id: "Unassigned",
      annual_revenue: %{currency_code: "EUR", amount_micros: 1_000_000}
    })

    given("crm.add_company", %{name: "B"})
    given("crm.add_company", %{name: "C"})
    {:ok, view, _} = live(signed_in(conn), "/companies")
    view |> form("#company-group", dimension: "owner") |> render_change()

    [first, second] =
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#companies th")
      |> Enum.map(&LazyHTML.text/1)

    assert first =~ "1 company"
    assert first =~ "1.00 EUR"
    assert second =~ "2 companies"
    refute second =~ "EUR"
    view |> element("#directory-fields") |> render_click()
    view |> element("#column-owner") |> render_click()
    refute has_element?(view, "#company-group option[value=owner]")
    refute has_element?(view, "#companies th")
  end

  test "industry IDs distinguish visually identical names and missing assignments across pages",
       %{conn: conn} do
    for {name, version} <- Enum.with_index(["Software", "Software\u200B", "Unknown"]) do
      given("crm.add_industry", %{tree_id: "directory", expected_version: version, name: name})
    end

    ids = Map.new(Crm.Industries.Directory.current().industries, &{&1.name, &1.industry_id})
    plain = ids["Software"]
    invisible = ids["Software\u200B"]
    unknown = ids["Unknown"]

    for {name, industry, amount} <- [
          {"A", plain, 1},
          {"B", unknown, 2},
          {"Z", invisible, 4},
          {"ZZ", plain, 8}
        ] do
      company =
        given(
          "crm.add_company",
          %{
            name: name,
            annual_revenue: %{currency_code: "EUR", amount_micros: amount * 1_000_000}
          },
          :company_id
        )

      given("crm.set_company_industry", %{
        company_id: company,
        industry_id: industry,
        expected_revision: 0,
        expected_lifecycle_revision: 0,
        expected_tree_version: 3
      })
    end

    given("crm.add_company", %{name: "C"})
    signed = signed_in(conn)
    {:ok, view, _} = live(signed, "/companies")
    view |> form("#company-group", dimension: "industry_id") |> render_change()
    [first, literal, missing, second] = industry_headings(view)
    assert first =~ "Software (ID #{plain}) 2 on this page"
    assert first =~ "2 companies"
    assert first =~ "9.00 EUR"
    assert literal =~ "Unknown (ID #{unknown})"
    assert literal =~ "2.00 EUR"
    assert missing =~ "Unknown (no assignment)"
    refute missing =~ "EUR"
    assert second =~ "Software\u200B (ID #{invisible}) 1 on this page"
    assert second =~ "1 company"
    assert second =~ "4.00 EUR"
    assert has_element?(view, "#company-footer", "15.00 EUR")

    for n <- 1..22, do: given("crm.add_company", %{name: "Middle #{n}"})
    send(view.pid, :directory_access)
    [only, _, _] = industry_headings(view)
    assert only =~ "Software (ID #{plain}) 1 on this page"
    assert only =~ "2 companies"
    assert only =~ "9.00 EUR"
    view |> element("[phx-click='directory:next']") |> render_click()
    assert [^second, ^only] = industry_headings(view)
    assert has_element?(view, "#company-footer", "27 companies")
    assert has_element?(view, "#company-footer", "15.00 EUR")

    revoke_industry_access(signed)
    send(view.pid, :directory_access)
    refute has_element?(view, "#company-group option[value=industry_id]")
    refute render(view) =~ plain
    refute render(view) =~ invisible
  end

  test "an active parent includes the archived direct assignment with its full path", %{
    conn: conn
  } do
    given("crm.add_industry", %{tree_id: "directory", expected_version: 0, name: "Manufacturing"})
    [parent] = Crm.Industries.Directory.current().industries

    given("crm.add_industry", %{
      tree_id: "directory",
      expected_version: 1,
      name: "Pharma",
      parent_id: parent.industry_id
    })

    child = Enum.find(Crm.Industries.Directory.current().industries, &(&1.name == "Pharma"))
    id = given("crm.add_company", %{name: "North"}, :company_id)
    given("crm.add_company", %{name: "Other"})

    given("crm.set_company_industry", %{
      company_id: id,
      industry_id: child.industry_id,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      expected_tree_version: 2
    })

    given("crm.archive_industry", %{
      tree_id: "directory",
      expected_version: 2,
      industry_id: child.industry_id
    })

    {:ok, view, _} = live(signed_in(conn), "/companies")
    view |> form("#company-group", dimension: "industry_id") |> render_change()
    view |> element("#directory-filter") |> render_click()
    [rule] = state(view).draft.children

    view
    |> form("#directory-editor", filter: %{rule.id => %{field: "industry_id"}})
    |> render_change()

    view
    |> form("#directory-editor", filter: %{rule.id => %{value: parent.industry_id}})
    |> render_submit()

    assert has_element?(view, "#companies th", "Manufacturing / Pharma (archived)")
    assert has_element?(view, "#companies th strong + span", "(ID #{child.industry_id})")
    assert has_element?(view, "#company-footer", "1 company")
    refute has_element?(view, "#companies", "Other")
  end

  test "preview preserves a saved filter selection while a new sort or layout clears it", %{
    conn: conn
  } do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    {:ok, view, _} = live(signed_in(conn), "/companies")
    view |> element("#directory-filter") |> render_click()
    [rule] = state(view).draft.children
    view |> form("#directory-editor", filter: %{rule.id => %{value: "North"}}) |> render_submit()
    view |> element("#views-new") |> render_click()
    view |> form("#view-save", name: "Northern") |> render_submit()
    view |> element("#select-#{id}") |> render_click()
    view |> element("#company-#{id} a") |> render_click()
    assert has_element?(view, "#company-preview")
    assert has_element?(view, "#company-selection", "Selected 1 of 1")
    view |> element("#preview-close") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 1 of 1")
    view |> element("#sort-name") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 0 of 1")
    view |> element("#select-#{id}") |> render_click()
    view |> element("#layout-board") |> render_click()
    refute has_element?(view, "#company-selection")
    view |> element("#layout-table") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 0 of 1")
  end

  defp industry_headings(view) do
    render(view)
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#companies th")
    |> Enum.map(fn th ->
      th |> LazyHTML.query("th > div > *") |> Enum.map_join(" ", &LazyHTML.text/1)
    end)
  end

  defp revoke_industry_access(conn) do
    caps = without(["crm.get_industry_tree"])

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
        token: Testing.credential("member-tim", caps),
        expires_at: DateTime.add(DateTime.utc_now(), 600)
      })
  end

  defp select_contact(signed, company, person) do
    row =
      ContractCall.row(signed, "crm.find_company_main_contact", %{
        company_id: company,
        candidate_id: person
      })

    given("crm.select_main_contact", %{
      company_id: company,
      person_id: person,
      expected_revision: row.revision
    })
  end

  defp state(view), do: :sys.get_state(view.pid).socket.assigns
end
