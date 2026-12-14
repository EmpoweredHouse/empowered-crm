defmodule CrmWeb.FormulaAdviceTest do
  use CrmWeb.LiveCase
  alias Crm.Metrics.DraftingMock
  @path "/settings/accounts?section=metrics"
  @reply Jason.encode!(%{
           operation: "multiply",
           term: "months",
           rate: "20000",
           months: "3",
           expected: "60000",
           questions: ["Should the term be capped?"]
         })

  test "confirm exact synthetic request once and copy without saving", %{conn: conn} do
    {v, id} = open(conn)
    v |> form("form[id^=formula-editor]") |> render_submit()
    assert has_element?(v, "[phx-click=save_metric_formula]")
    preview(v)
    bytes = v |> element("#outbound") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()
    refute bytes =~ "Private"
    refute bytes =~ id

    Hammox.expect(DraftingMock, :suggest, fn body, check ->
      assert check.()
      assert body == bytes
      {:ok, @reply}
    end)

    click(v, "#confirm-advice")
    render_async(v)
    assert has_element?(v, "#proposal", "Should the term be capped?")
    assert has_element?(v, "#proposal input[value='60000']")
    v |> form("#proposal") |> render_submit()
    refute has_element?(v, "[phx-click=save_metric_formula]")
    refute has_element?(v, "#proposal")
    assert Crm.Metrics.Timeline.package(Crm.Metrics.Timeline.get(id), 1) == nil
    v |> form("form[id^=formula-editor]") |> render_submit()
    assert has_element?(v, "#formula-results", "60,000")
  end

  test "unsafe, malformed, incorrect and unavailable replies allow only a newly confirmed retry",
       %{conn: conn} do
    {v, _} = open(conn)
    n = Crm.Repo.aggregate("ehos_contract_events", :count)

    for result <- [
          :unavailable,
          {:ok, "{"},
          {:ok, String.duplicate("x", 4097)},
          {:ok, String.replace(@reply, "60000", "60001")},
          {:ok, String.replace(@reply, "multiply", "execute")},
          {:ok, String.replace(@reply, "Should the term be capped?", "unsafe text")},
          {:ok, String.replace(@reply, "{", ~s({"rate":"1",))}
        ] do
      Hammox.expect(DraftingMock, :suggest, fn _, _ -> result end)
      preview(v)
      token = attribute(v, "#confirm-advice", "phx-value-token")
      click(v, "#confirm-advice")
      render_async(v)
      assert has_element?(v, "[role=status]", "Suggestion unavailable")
      refute has_element?(v, "#proposal")
      render_click(with_target(v, "#metric-panel"), "confirm_advice", %{token: token})
      assert has_element?(v, "#formula-rule input[value='20000']")
    end

    answer(v)
    assert has_element?(v, "#proposal")
    assert Crm.Repo.aggregate("ehos_contract_events", :count) == n
  end

  test "a manual edit cancels a pending suggestion and preserves the edit", %{conn: conn} do
    {v, _} = open(conn)
    {pid, _} = waiting(v)
    monitor = Process.monitor(pid)

    v
    |> form("form[id^=formula-editor]", formula: %{nodes: %{r1: %{value: "24000"}}})
    |> render_change()

    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 1000
    refute has_element?(v, "#proposal")
    assert has_element?(v, "#formula-rule input[value='24000']")
  end

  test "a revoked session cannot receive a pending result and signing in restores access", %{
    conn: conn
  } do
    signed = signed_in(conn)
    {v, id} = open_signed(signed)
    {pid, _} = waiting(v)

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    send(pid, :answer)
    render_async(v)
    refute has_element?(v, "#proposal")
    refute has_element?(v, "#ask-advice")

    {:ok, limited, _} =
      live(signed_in(conn, "limited", without(["crm.save_metric_formula"])), @path)

    click(limited, "[phx-click=select][phx-value-id='#{id}']")
    refute has_element?(limited, "#ask-advice")
    {:ok, restored, _} = live(signed_in(conn), @path)
    click(restored, "[phx-click=select][phx-value-id='#{id}']")
    assert has_element?(restored, "#ask-advice")
  end

  test "only an approved alias leaves the editor and an archived source blocks copy", %{
    conn: conn
  } do
    field = Ecto.UUID.generate()

    given("crm.define_custom_field", %{
      field_id: field,
      key: "confidential",
      record_kind: "company",
      name: "Private rate",
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      constraints: ~s({"currency":"EUR"}),
      field_type: "money"
    })

    {v, _} = open(conn)
    token = attribute(v, "#ask-advice select[name=rate] option:last-child", "value")

    v
    |> form("#ask-advice", description: "Multiply monthly rate by contract months", rate: token)
    |> render_submit()

    Hammox.expect(DraftingMock, :suggest, fn body, check ->
      assert check.()
      refute body =~ field
      refute body =~ "Private"
      refute body =~ "20000"
      [message] = Jason.decode!(body)["messages"]
      assert Jason.decode!(message["content"])["aliases"] == %{"rate" => "EUR/month"}
      {:ok, @reply}
    end)

    click(v, "#confirm-advice")
    render_async(v)
    assert has_element?(v, "#proposal", "Private rate")
    given("crm.archive_custom_field", %{field_id: field, expected_version: 1})
    v |> form("#proposal") |> render_submit()
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
    assert has_element?(v, "#formula-rule input[value='20000']")
  end

  test "another save invalidates the preview before confirmation", %{conn: conn} do
    {v, id} = open(conn)
    preview(v)

    given("crm.save_metric_formula", %{
      metric_id: id,
      version: 1,
      expected_revision: 1,
      formula_json: Crm.Metrics.Package.template("bookings")
    })

    Hammox.deny(DraftingMock, :suggest, 2)
    click(v, "#confirm-advice")
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
  end

  test "an expired confirmation cancels the worker and leaves tests available", %{conn: conn} do
    {v, _} = open(conn)
    {pid, token} = waiting(v)
    monitor = Process.monitor(pid)
    Phoenix.LiveView.send_update(v.pid, CrmWeb.MetricsPanel, id: "metric-panel", expired: token)
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 1000
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
    v |> form("form[id^=formula-editor]") |> render_submit()
    assert has_element?(v, "#formula-results", "60,000")
  end

  test "forged text and browser field indices cannot enter the preview", %{conn: conn} do
    {v, _} = open(conn)
    submission = attribute(v, "#ask-advice input[name=submission]", "value")

    for {description, rate} <- [
          {"private text", ""},
          {"Multiply monthly rate by contract months", "field_0"}
        ] do
      render_submit(with_target(v, "#metric-panel"), "ask_advice", %{
        submission: submission,
        description: description,
        rate: rate,
        months: ""
      })

      refute has_element?(v, "#confirm-advice")
      assert has_element?(v, "[role=status]", "Suggestion unavailable")
    end
  end

  for {key, term, months, expected} <- [
        {"abv", "capped", "3", "60000"},
        {"arr", "annual", "12", "240000"}
      ] do
    test "#{key} keeps required synthetic cases and cannot activate", %{conn: conn} do
      {v, _} = open_signed(signed_in(conn), unquote(key))
      [description] = Map.values(Crm.Metrics.Proposal.rules(unquote(key)))
      v |> form("#ask-advice", description: description) |> render_submit()

      Hammox.expect(DraftingMock, :suggest, fn _, _ ->
        {:ok,
         Jason.encode!(
           Map.merge(Jason.decode!(@reply), %{
             "term" => unquote(term),
             "months" => unquote(months),
             "expected" => unquote(expected)
           })
         )}
      end)

      click(v, "#confirm-advice")
      render_async(v)
      v |> form("#proposal") |> render_submit()
      assert has_element?(v, "[role=status]", "Copied")
      v |> form("form[id^=formula-editor]") |> render_submit()
      assert has_element?(v, "[phx-click=save_metric_formula]")
      click(v, "[phx-click=save_metric_formula]")
      assert render(v) =~ "Saved v1 · passing"
      refute has_element?(v, "#activate-formula")
    end
  end

  defp waiting(v) do
    parent = self()

    Hammox.expect(DraftingMock, :suggest, fn _, _ ->
      send(parent, {:waiting, self()})

      receive do
        :answer -> {:ok, @reply}
      end
    end)

    preview(v)
    token = attribute(v, "#confirm-advice", "phx-value-token")
    click(v, "#confirm-advice")
    assert_receive {:waiting, pid}, 1000
    {pid, token}
  end

  defp answer(v) do
    Hammox.expect(DraftingMock, :suggest, fn _, _ -> {:ok, @reply} end)
    preview(v)
    click(v, "#confirm-advice")
    render_async(v)
  end

  defp attribute(v, selector, name),
    do:
      render(v)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute(name)
      |> hd()

  defp click(v, selector), do: v |> element(selector) |> render_click()

  defp preview(v),
    do:
      v
      |> form("#ask-advice", description: "Multiply monthly rate by contract months")
      |> render_submit()

  defp open(conn), do: open_signed(signed_in(conn))

  defp open_signed(conn, key \\ "bookings") do
    id = Ecto.UUID.generate()

    given("crm.define_metric", %{
      metric_id: id,
      definition: %{
        key: key,
        name: "Private",
        meaning: "Private meaning",
        abbreviation: "BKG",
        record_kind: "company",
        output_type: "money",
        mode: "formula",
        read_scope: "explicit_grants",
        aggregation: "sum",
        surfaces: ["table"]
      }
    })

    {:ok, v, _} = live(conn, @path)
    click(v, "[phx-click=select][phx-value-id='#{id}']")
    {v, id}
  end
end
