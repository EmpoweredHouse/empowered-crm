defmodule CrmWeb.FormulaAdviceTest do
  use CrmWeb.LiveCase
  alias Crm.Metrics.{DraftingImpl, DraftingMock}
  @path "/settings/accounts?section=metrics"
  @rate %{unit: "EUR/month", value: "20000"}
  @months %{unit: "month", value: "3"}
  @times %{op: "*"}
  @year %{unit: "month", value: "12"}
  @reply Jason.encode!(%{
           expression: [@rate, @months, @times],
           a: nil,
           b: nil,
           questions: ["Should the term be capped?"]
         })

  test "sign out during preflight blocks inference", %{conn: conn} do
    signed = signed_in(conn)
    {v, _} = open_signed(signed)
    parent = self()

    Req.Test.stub(DraftingImpl, fn conn ->
      case conn.request_path do
        "/api/v1/endpoints/zdr" ->
          Req.Test.json(conn, %{
            data: [
              %{
                model_id: "openai/gpt-6.1-terra",
                provider_name: "Azure",
                tag: "azure",
                status: 0,
                safety_retention: false,
                supported_parameters: ~w(response_format structured_outputs max_completion_tokens)
              }
            ]
          })

        "/api/v1/key" ->
          send(parent, {:preflight, self()})

          receive do
            :resume ->
              Req.Test.json(conn, %{
                data: %{
                  is_management_key: false,
                  is_provisioning_key: false,
                  limit: 10,
                  limit_reset: "monthly",
                  limit_remaining: 5,
                  include_byok_in_limit: true
                }
              })
          end

        "/api/v1/chat/completions" ->
          send(parent, :inference)
          Plug.Conn.send_resp(conn, 403, "denied")
      end
    end)

    options = [enabled: true, key: "synthetic", req_options: [plug: {Req.Test, DraftingImpl}]]

    Hammox.expect(DraftingMock, :suggest, fn body, check ->
      DraftingImpl.suggest(
        body,
        fn ->
          allowed = check.()
          send(parent, {:authorized, allowed})
          allowed
        end,
        options
      )
    end)

    preview(v)
    click(v, "#confirm-advice")
    assert_receive {:preflight, pid}, 1000

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    send(pid, :resume)
    assert_receive {:authorized, false}, 1000
    render_async(v)
    refute_received :inference
    refute has_element?(v, "#proposal")
  end

  test "one suggestion survives invalid expectations and local corrections", %{conn: conn} do
    {v, _} = open(conn)
    answer(v)
    refute render(v) =~ ~r/60,?000/
    token = attribute(v, "#proposal input[name=token]", "value")

    for expected <- ["", "unknown", "bad"] do
      check_total(v, expected)
      assert has_element?(v, "#proposal [role=alert]", "Enter")
      refute render(v) =~ ~r/60,?000/
    end

    check_total(v, "60001")
    assert has_element?(v, "#proposal [role=alert]", "EUR 60,001")
    assert has_element?(v, "#proposal [role=alert]", "EUR 60,000")

    render_submit(with_target(v, "#metric-panel"), "check_advice", %{
      token: token,
      proposal: %{cases: %{"0" => %{expected: "60000"}}}
    })

    assert has_element?(v, "#proposal [role=alert]")
    v |> form("#proposal", proposal: %{nodes: %{r2: %{value: "4"}}}) |> render_submit()
    assert has_element?(v, "#proposal [role=alert]", "EUR 80,000")
    assert has_element?(v, "#proposal input[value='4']")
    check_total(v, "80000")
    assert has_element?(v, "#proposal", "Copy to draft")
    v |> form("#proposal") |> render_submit()
    v |> form("form[id^=formula-editor]") |> render_submit()
    assert has_element?(v, "#formula-results", "80,000")
  end

  test "a bound sample rate retains invalid edits and can be corrected before copying", %{
    conn: conn
  } do
    {v, _} = bound_rate_proposal(conn)

    recover_rate(v, "proposal[cases][0][inputs][rate]", fn rate ->
      %{cases: %{"0" => %{inputs: %{rate: rate}}}}
    end)
  end

  test "a constant rate retains invalid edits and can be corrected before copying", %{conn: conn} do
    {v, _} = open(conn)
    answer(v)

    recover_rate(v, "proposal[nodes][r1][value]", fn rate ->
      %{nodes: %{r1: %{value: rate}}}
    end)
  end

  test "a constant-only proposal rejects an unexpected sample rate", %{conn: conn} do
    {v, _} = open(conn)
    answer(v)
    assert has_element?(v, "#proposal input[name='proposal[nodes][r1][value]']")
    refute has_element?(v, "#proposal input[name='proposal[cases][0][inputs][rate]']")

    v
    |> form("#proposal", proposal: %{cases: %{"0" => %{expected: "60000"}}})
    |> render_submit(proposal: %{cases: %{"0" => %{inputs: %{rate: "20000"}}}})

    refute has_element?(v, "#proposal")
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
  end

  test "revoked access after mismatch prevents a corrected check", %{conn: conn} do
    signed = signed_in(conn)
    {v, _} = open_signed(signed)
    answer(v)
    check_total(v, "60001")

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    check_total(v, "60000")
    refute has_element?(v, "#proposal")
    refute has_element?(v, "#ask-advice")
  end

  test "altering bindings after disagreement invalidates the proposal", %{conn: conn} do
    {v, _} = open(conn)
    answer(v)
    check_total(v, "60001")
    token = attribute(v, "#proposal input[name=token]", "value")

    render_submit(with_target(v, "#metric-panel"), "check_advice", %{
      token: token,
      proposal: %{bindings: %{rate: "altered"}, cases: %{"0" => %{expected: "60000"}}}
    })

    refute has_element?(v, "#proposal")
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
  end

  test "cancel after disagreement restores manual edits", %{conn: conn} do
    {v, _} = open(conn)

    v
    |> form("form[id^=formula-editor]", formula: %{nodes: %{r1: %{value: "24000"}}})
    |> render_change()

    answer(v)
    check_total(v, "60001")
    click(v, "[phx-click=cancel_advice]")
    refute has_element?(v, "#proposal")
    assert has_element?(v, "#formula-rule input[value='24000']")
  end

  test "another save after disagreement prevents retry", %{conn: conn} do
    {v, id} = open(conn)
    answer(v)
    check_total(v, "60001")

    given("crm.save_metric_formula", %{
      metric_id: id,
      version: 1,
      expected_revision: 1,
      formula_json: Crm.Metrics.Package.template("bookings")
    })

    check_total(v, "60000")
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
    refute has_element?(v, "#proposal")
  end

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
    refute render(v) =~ ~r/60,?000/
    refute has_element?(v, "#proposal input[value='60000']")
    v |> form("#proposal", proposal: %{cases: %{"0" => %{expected: "60000"}}}) |> render_submit()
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
          {:ok, Jason.encode!(Map.put(Jason.decode!(@reply), "expected", "60000"))},
          {:ok, String.replace(@reply, "*", "execute")},
          {:ok, String.replace(@reply, "Should the term be capped?", "unsafe text")},
          {:ok, String.replace(@reply, "{", ~s({"a":"1",))}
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
    {v, field} = bound_rate_proposal(conn)
    check_total(v, "60001")
    assert has_element?(v, "#proposal [role=alert]", "EUR 60,000")

    v
    |> form("#proposal", proposal: %{cases: %{"0" => %{inputs: %{rate: "21000"}}}})
    |> render_submit()

    assert has_element?(v, "#proposal [role=alert]", "EUR 63,000")
    given("crm.archive_custom_field", %{field_id: field, expected_version: 1})
    v |> form("#proposal", proposal: %{cases: %{"0" => %{expected: "60000"}}}) |> render_submit()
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

  test "a reader cannot preview or confirm a suggestion", %{conn: conn} do
    parent = self()

    Hammox.stub(DraftingMock, :suggest, fn _, _ ->
      send(parent, :unexpected_request)
      :unavailable
    end)

    reads =
      ~w(crm.list_metrics crm.find_metric crm.find_metric_formula crm.list_companies crm.find_company crm.list_opportunities crm.find_opportunity)

    {v, _} = open_signed(signed_in(conn, "reader", reads))
    assert has_element?(v, "#formula-title")
    refute has_element?(v, "#ask-advice")
    panel = with_target(v, "#metric-panel")

    render_submit(panel, "ask_advice", %{
      submission: Ecto.UUID.generate(),
      description: "Total monthly charges",
      period: "for the full contract",
      rate: "",
      months: ""
    })

    refute has_element?(v, "#confirm-advice")
    render_click(panel, "confirm_advice", %{token: Ecto.UUID.generate()})
    render_async(v)
    refute has_element?(v, "#proposal")
    refute_received :unexpected_request
  end

  test "forged text and browser field indices cannot enter the preview", %{conn: conn} do
    {v, _} = open(conn)
    submission = attribute(v, "#ask-advice input[name=submission]", "value")

    for {description, rate} <- [
          {"private text", ""},
          {"Total monthly charges", "field_0"}
        ] do
      render_submit(with_target(v, "#metric-panel"), "ask_advice", %{
        submission: submission,
        description: description,
        period: "for the full contract",
        rate: rate,
        months: ""
      })

      refute has_element?(v, "#confirm-advice")
      assert has_element?(v, "[role=status]", "Suggestion unavailable")
    end
  end

  test "an uncapped ABV reply fails the independent long contract case", %{conn: conn} do
    {v, _} = open_signed(signed_in(conn), "abv")
    period = hd(Crm.Metrics.Proposal.periods("abv"))

    v
    |> form("#ask-advice", description: "Total monthly charges", period: period)
    |> render_submit()

    Hammox.expect(DraftingMock, :suggest, fn _, _ ->
      {:ok,
       Jason.encode!(%{
         expression: [%{ref: "a"}, %{ref: "c"}, @year, %{ref: "b"}, %{op: "if"}, @times],
         a: "20000",
         b: "3",
         questions: ["Is the rate monthly?"]
       })}
    end)

    click(v, "#confirm-advice")
    render_async(v)
    refute has_element?(v, "#proposal")
    assert has_element?(v, "[role=status]", "Suggestion unavailable")
  end

  for key <- ~w(abv arr) do
    test "#{key} keeps required synthetic cases and cannot activate", %{conn: conn} do
      key = unquote(key)
      {v, _} = open_signed(signed_in(conn), key)
      period = hd(Crm.Metrics.Proposal.periods(key))

      v
      |> form("#ask-advice", description: "Total monthly charges", period: period)
      |> render_submit()

      tokens =
        if key == "arr",
          do: [%{ref: "a"}, @year, @times],
          else: [
            %{ref: "a"},
            %{ref: "c"},
            @year,
            %{ref: "b"},
            @year,
            %{op: "min"},
            %{op: "if"},
            @times
          ]

      Hammox.expect(DraftingMock, :suggest, fn _, _ ->
        {:ok,
         Jason.encode!(%{
           expression: tokens,
           a: "20000",
           b: if(key == "abv", do: "3"),
           questions: ["Is the rate monthly?"]
         })}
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

  defp recover_rate(v, name, params) do
    check_total(v, "60001")

    for rate <- ["", "abc", "21000"] do
      v |> form("#proposal", proposal: params.(rate)) |> render_submit()
      assert has_element?(v, "#proposal [role=alert]")
      assert attribute(v, "#proposal input[name='#{name}']", "value") == rate
    end

    assert has_element?(v, "#proposal [role=alert]", "EUR 63,000")
    check_total(v, "63000")
    assert has_element?(v, "#proposal button", "Copy to draft")
    v |> form("#proposal") |> render_submit()
    refute has_element?(v, "#proposal")
    v |> form("form[id^=formula-editor]") |> render_submit()
    assert has_element?(v, "#formula-results", "63,000")
  end

  defp bound_rate_proposal(conn) do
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
    |> form("#ask-advice",
      description: "Total monthly charges",
      period: "for the full contract",
      rate: token
    )
    |> render_submit()

    Hammox.expect(DraftingMock, :suggest, fn body, check ->
      assert check.()
      refute body =~ field
      refute body =~ "Private"
      refute body =~ "20000"
      [message] = Jason.decode!(body)["messages"]
      assert Jason.decode!(message["content"])["aliases"] == %{"a" => "EUR/month"}

      {:ok,
       Jason.encode!(%{
         expression: [%{ref: "a"}, @months, @times],
         a: "20000",
         b: nil,
         questions: ["Is the rate monthly?"]
       })}
    end)

    click(v, "#confirm-advice")
    render_async(v)
    assert has_element?(v, "#proposal", "Private rate")
    {v, field}
  end

  defp check_total(v, expected) do
    v |> form("#proposal", proposal: %{cases: %{"0" => %{expected: expected}}}) |> render_submit()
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
      |> form("#ask-advice",
        description: "Total monthly charges",
        period: "for the full contract"
      )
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
