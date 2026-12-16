defmodule CrmWeb.MetricsLiveTest do
  use CrmWeb.LiveCase
  @path "/settings/accounts?section=metrics"
  @admin ~w(crm.define_metric crm.revise_metric crm.activate_manual_metric crm.set_metric_enabled crm.restore_metric_version crm.metric_dependencies)
  @member ~w(crm.list_metrics crm.find_metric crm.list_companies crm.find_company)
  defp click(v, selector), do: v |> element(selector) |> render_click()

  defp definition(key),
    do: %{
      key: key,
      name: "Bookings #{key}",
      abbreviation: "BKG",
      meaning: "Confirmed sales",
      record_kind: "company",
      output_type: "money",
      mode: "manual",
      read_scope: "explicit_grants",
      aggregation: "sum",
      surfaces: ["table"]
    }

  defp seed(key) do
    id = Ecto.UUID.generate()
    given("crm.define_metric", %{metric_id: id, definition: definition(key)})
    activate(id, 1, 1)
    given("crm.set_metric_enabled", %{metric_id: id, expected_revision: 2, enabled: true})
    id
  end

  defp activate(id, r, v),
    do:
      given("crm.activate_manual_metric", %{
        metric_id: id,
        expected_revision: r,
        version: v,
        confirmed: true,
        effective_date: "2026-12-01"
      })

  defp field(id), do: "[phx-click='workspace:field'][phx-value-id='#{id}']"

  test "preview, save, confirm and enable a formula with separate submissions", %{conn: conn} do
    grants =
      @admin ++
        @member ++ ~w(crm.save_metric_formula crm.activate_metric_formula crm.find_metric_formula)

    {:ok, v, _} = live(signed_in(conn, "manager", grants), @path)

    v
    |> form("form[id^=metric-editor]",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Confirmed sales",
        mode: "formula",
        output_type: "money",
        aggregation: "sum",
        table: true
      }
    )
    |> render_submit()

    assert has_element?(v, "#formula-rule input[value='20000']")
    refute has_element?(v, "textarea[name='formula[cases]']")
    v |> form("form[id^=formula-editor]") |> render_submit()
    assert render(v) =~ "Examples passed"
    refute has_element?(v, "#activate-formula")
    click(v, "[phx-click=save_metric_formula]")
    assert render(v) =~ "Saved v1 · passing"

    v
    |> form("#activate-formula", definition: %{effective_date: "2026-12-01", confirmed: true})
    |> render_submit()

    assert render(v) =~ "Active v1 · Bookings"
    assert render(v) =~ "Disabled"
    click(v, "[phx-click=set_metric_enabled]")
    assert render(v) =~ "Enabled"

    v
    |> form("form[id^=metric-editor]", definition: %{name: "Revised bookings"})
    |> render_submit()

    change_example(v, %{
      nodes: %{r1: %{value: "20000.50"}},
      cases: %{"0" => %{expected: "60001.50"}}
    })

    run_examples(v)
    click(v, "[phx-click=save_metric_formula]")
    assert has_element?(v, "#activation-review", "Changes to definition, rule, test cases")
    assert has_element?(v, "#activation-review", "Active v1")
    assert has_element?(v, "#activation-review", "Draft v2")
    click(v, "[phx-click=set_metric_enabled]")
    assert render(v) =~ "Active v1 · Bookings"
    assert render(v) =~ "Disabled"
  end

  test "independent grants are required even on direct navigation", %{conn: conn} do
    for grants <- [@admin, @member, @admin ++ (@member -- ["crm.find_company"])] do
      {:ok, v, _} = live(signed_in(conn, "limited", grants), @path)
      refute has_element?(v, "form[id^=metric-editor]")
    end
  end

  test "review the manual draft, activate, switch, revise and restore under current grants", %{
    conn: conn
  } do
    signed = signed_in(conn, "manager", @admin ++ @member)
    {:ok, v, html} = live(signed, @path)
    assert html =~ "Exclude personal data"

    v
    |> form("form[id^=metric-editor]",
      definition: %{
        key: "abv",
        name: "Bookings",
        abbreviation: "ABV",
        meaning: "Confirmed sales",
        output_type: "money",
        aggregation: "sum",
        table: true
      }
    )
    |> render_submit()

    assert render(v) =~ "No active version"

    v
    |> form("#activate-metric", definition: %{effective_date: "2026-12-01", confirmed: true})
    |> render_submit()

    assert render(v) =~ "Disabled"
    click(v, "[phx-click=set_metric_enabled]")
    assert render(v) =~ "Enabled"
    v |> form("form[id^=metric-editor]", definition: %{name: "New bookings"}) |> render_submit()
    assert render(v) =~ "Active v1 · Bookings"

    v
    |> form("#activate-metric", definition: %{effective_date: "2026-12-02", confirmed: true})
    |> render_submit()

    assert render(v) =~ "Active v2 · New bookings"
    click(v, "[phx-click=version]")
    click(v, "[phx-click=restore_metric_version]")
    assert render(v) =~ "Version 3"
    assert render(v) =~ "Active v2 · New bookings"

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    click(v, "[phx-click=set_metric_enabled]")
    refute render(v) =~ "New bookings"
  end

  test "mixed columns with identical IDs remain distinct across pages, reconnect and disable", %{
    conn: conn
  } do
    company = given("crm.add_company", %{name: "North"}, :company_id)
    [{id, k} | _] = Enum.sort(for i <- 1..21, do: {seed("m_#{i}"), "m_#{i}"})

    given("crm.define_custom_field", %{
      field_id: id,
      key: "region",
      record_kind: "company",
      name: "Region",
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      constraints: "{}",
      field_type: "boolean"
    })

    signed = signed_in(conn)
    {:ok, v, _} = live(signed, "/companies")
    click(v, "#workspace-menu")
    click(v, field(id))
    click(v, field("metric:" <> id))
    click(v, "[phx-click='workspace:fields']")
    assert has_element?(v, field(id), "Region")
    assert has_element?(v, field("metric:" <> id), "Bookings")
    click(v, "#workspace-publish")
    assert has_element?(v, "#workspace-review", "Bookings #{k}, Region")

    [token | _] =
      render(v)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#workspace-review input")
      |> LazyHTML.attribute("value")

    given("crm.revise_metric", %{metric_id: id, expected_revision: 3, definition: definition(k)})
    activate(id, 4, 2)
    {:ok, recovered, _} = live(signed, "/companies")
    render_change(recovered, "workspace:recover", %{"submission" => token})
    refute has_element?(recovered, "#workspace-confirm")
    v |> form("#workspace-review") |> render_submit()
    refute has_element?(v, "#workspace-confirm")
    click(v, "#workspace-publish")
    before = Crm.DirectoryViews.read("member-tim", :company)
    v |> form("#workspace-review") |> render_submit()
    assert has_element?(v, "th", "Bookings #{k}")
    assert has_element?(v, "th", "Region")

    given("crm.set_company_custom_value", %{
      company_id: company,
      field_id: id,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      expected_field_version: 1,
      value_json: ~s|{"type":"boolean","value":false}|
    })

    send(v.pid, :directory_access)
    assert has_element?(v, "td", "false")
    assert has_element?(v, "td", "Unavailable")
    assert Crm.DirectoryViews.read("member-tim", :company) == before
    given("crm.set_metric_enabled", %{metric_id: id, expected_revision: 5, enabled: false})
    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    refute render(v) =~ "North"
    refute render(v) =~ "Bookings #{k}"
  end

  defp open_formula(conn, key, extra \\ []) do
    grants =
      @admin ++
        @member ++
        ~w(crm.save_metric_formula crm.activate_metric_formula crm.find_metric_formula) ++ extra

    {:ok, v, _} = live(signed_in(conn, "manager", grants), @path)

    v
    |> form("form[id^=metric-editor]",
      definition: %{
        key: key,
        name: String.upcase(key),
        abbreviation: "BKG",
        meaning: "Confirmed sales",
        mode: "formula",
        output_type: "money",
        aggregation: "sum",
        table: true
      }
    )
    |> render_submit()

    v
  end

  defp run_examples(v), do: v |> form("form[id^=formula-editor]") |> render_submit()

  defp change_example(v, attrs),
    do: v |> form("form[id^=formula-editor]", formula: attrs) |> render_change()

  test "an ABV administrator tries a day rate across December and keeps the saved yearly snapshots",
       %{conn: conn} do
    v = open_formula(conn, "abv")
    run_examples(v)
    assert has_element?(v, "#formula-results", "EUR 60,000")
    assert has_element?(v, "#formula-results", "EUR 240,000")
    click(v, "[phx-value-action=daily]")
    refute has_element?(v, "#formula-results")
    run_examples(v)
    assert has_element?(v, "#formula-results", "EUR 48,237.50")
    assert has_element?(v, "#formula-results", "EUR 48,450")

    change_example(v, %{
      trial: %{date: "2027-03-01", inputs: %{rate: "850.50", months: "3", indefinite: "false"}}
    })

    refute has_element?(v, "[phx-click=save_metric_formula]")
    click(v, "[phx-click=try_formula]")
    assert has_element?(v, "#trial-result", "EUR 48,478.50")
    click(v, "[phx-value-action=add-case]")
    run_examples(v)
    assert has_element?(v, "#formula-results tbody tr:nth-child(7)", "Pass")
    change_example(v, %{cases: %{"6" => %{expected: "0"}}})
    run_examples(v)
    assert has_element?(v, "#formula-results tbody tr:nth-child(7)", "Fail")
    change_example(v, %{cases: %{"6" => %{expected: "48,478.50"}}})
    run_examples(v)
    click(v, "[phx-click=save_metric_formula]")
    assert has_element?(v, "#formula-results", "EUR 48,478.50")
    refute has_element?(v, "#activate-formula")
    v |> form("form[id^=metric-editor]", definition: %{name: "New ABV"}) |> render_submit()
    change_example(v, %{rows: %{"1" => %{value: "229"}}})
    run_examples(v)
    assert has_element?(v, "[role=alert]", "Increase its version")
    refute has_element?(v, "[phx-click=save_metric_formula]")
    change_example(v, %{rows: %{"1" => %{version: "2"}}})
    run_examples(v)
    assert has_element?(v, "#formula-results", "EUR 48,662.50")
    click(v, "[phx-click=version][phx-value-step='-1']")
    assert has_element?(v, "#formula-results", "EUR 48,450")
    refute has_element?(v, "#formula-results", "EUR 48,662.50")
  end

  test "ARR distinguishes unknown from zero and refuses excess precision without losing the form",
       %{conn: conn} do
    v = open_formula(conn, "arr")
    change_example(v, %{trial: %{inputs: %{rate: ""}}})
    click(v, "[phx-click=try_formula]")
    assert has_element?(v, "#trial-result", "Unknown")
    change_example(v, %{trial: %{inputs: %{rate: "0"}}})
    click(v, "[phx-click=try_formula]")
    assert has_element?(v, "#trial-result", "EUR 0")
    change_example(v, %{trial: %{inputs: %{rate: "0.0000001"}}})
    click(v, "[phx-click=try_formula]")
    assert has_element?(v, "[role=alert]", "six decimal places")
    change_example(v, %{trial: %{inputs: %{rate: "0.000001"}}})
    click(v, "[phx-click=try_formula]")
    assert has_element?(v, "#trial-result", "EUR 0.000012")
    run_examples(v)
    click(v, "[phx-click=save_metric_formula]")
    refute has_element?(v, "#activate-formula")
  end

  test "a named field can replace a constant and be reviewed without a field identifier", %{
    conn: conn
  } do
    given("crm.define_custom_field", %{
      field_id: Ecto.UUID.generate(),
      key: "booked",
      record_kind: "company",
      name: "Booked amount",
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      constraints: ~s({"currency":"EUR"}),
      field_type: "money"
    })

    v =
      open_formula(
        conn,
        "sales",
        ~w(crm.list_custom_fields crm.find_custom_field crm.list_company_custom_values)
      )

    assert has_element?(v, "#formula-rule option", "Booked amount · EUR/month")
    change_example(v, %{nodes: %{r1: %{choice: "field_1"}}})

    change_example(v, %{cases: %{"0" => %{inputs: %{field_1: "20,000.25"}, expected: "60000.75"}}})

    run_examples(v)
    assert has_element?(v, "#formula-results", "EUR 60,000.75")
    click(v, "[phx-click=save_metric_formula]")
    assert has_element?(v, "#activation-review", "Booked amount")
    assert has_element?(v, "#activation-review", "First activation")
  end
end
