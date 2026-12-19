Hammox.defmock(CrmWeb.FollowUpEvidenceMock, for: Crm.Tasks.Eligibility.Evidence)

defmodule CrmWeb.FollowUpTest do
  use CrmWeb.LiveCase

  alias CrmWeb.{
    ContractCall,
    FollowUpEvidenceMock,
    FollowUpPanel,
    RecordCommandMock,
    RecordSubmission
  }

  @source {"pilot", FollowUpEvidenceMock}
  @fields %{"title" => "Confirm terms", "assignee" => "me", "due" => "2026-12-25"}
  @named %{@fields | "assignee" => "member-ben"}

  setup %{conn: conn} do
    company = given("crm.add_company", %{name: "Harbor"}, :company_id)

    deal = fn name, owner ->
      given(
        "crm.create_opportunity",
        %{name: name, company_id: company, owner_id: owner},
        :opportunity_id
      )
    end

    given("crm.assign_account_owner", %{company_id: company, account_owner_id: "member-kim"})

    %{
      company: company,
      member: signed_in(conn),
      renewal: deal.("Renewal", "member-ana"),
      expansion: deal.("Expansion", "member-lee")
    }
  end

  test "Friday follow-up stays on the selected renewal without calculation access", c do
    {:ok, view, _} = live(c.member, "/opportunities?q=Renewal")
    view |> element("#preview-#{c.renewal}") |> render_click()
    assert has_element?(view, "#follow-up", "Renewal")
    refute has_element?(view, "#opportunity-preview")

    view
    |> form("#follow-up-form", title: "Confirm terms", due: "2026-12-25", assignee: "me")
    |> render_submit()

    assert [task] = ContractCall.rows(c.member, "crm.list_tasks")
    assert task.opportunity_ids == [c.renewal]
    assert task.assignee_id == "member-tim"
    assert has_element?(view, "#follow-up-#{task.task_id}", "2026-12-25")
    assert has_element?(view, "#follow-up-#{task.task_id}", "member-tim")
    refute has_element?(view, "#preview-#{c.expansion}")
  end

  test "only the same member on the same deal keeps a refused draft", c do
    {:ok, tim} = ContractCall.actor(c.member)
    {:ok, ben} = ContractCall.actor(signed_in(c.conn, "member-ben"))
    panel = FollowUpPanel.preview(tim, c.renewal, nil)
    preview = %{id: c.renewal, follow_up: %{panel | draft: @fields}}

    assert FollowUpPanel.preview(tim, c.renewal, preview).draft == @fields

    for {actor, id} <- [{tim, c.expansion}, {ben, c.renewal}] do
      fresh = FollowUpPanel.preview(actor, id, preview)
      assert fresh.draft == %{}
      refute fresh.submission.token == panel.submission.token
    end
  end

  test "missing fields, stale forms, other purposes and arbitrary recipients cannot create", c do
    {:ok, view, _} = live(c.member, "/opportunities")
    view |> element("#preview-#{c.renewal}") |> render_click()
    token = token(view)

    for fields <- [
          Map.delete(@fields, "assignee"),
          Map.delete(@fields, "due"),
          %{@fields | "due" => ""},
          @named,
          %{@fields | "assignee" => ["me"]}
        ] do
      render_submit(view, "create-follow-up", Map.put(fields, "submission", token))
    end

    view |> element("#preview-#{c.expansion}") |> render_click()
    render_submit(view, "create-follow-up", Map.put(@fields, "submission", token))
    assert {:error, _} = RecordSubmission.submit(c.member, :task, target(c), token, @fields)
    assert {:error, _} = submit(c, token, @fields, :self, c.expansion)
    assert {:error, _} = submit(%{c | member: signed_in(c.conn, "member-ben")}, token, @fields)
    assert [] == ContractCall.rows(c.member, "crm.list_tasks")
  end

  test "the second member completes the renewal without changing either deal or the account", c do
    assert ["member-kim", "member-ana", "member-lee"] = original = owners(c)
    for _ <- 1..2, do: evidence([target(c)], %{target(c) => true})
    assert {:ok, _} = submit(c, fresh(c), @named, @source)
    assert [task] = ContractCall.rows(c.member, "crm.list_tasks")
    assert task.assignee_id == "member-ben"
    assert task.opportunity_ids == [c.renewal]
    ben = signed_in(c.conn, "member-ben", without(["crm.timeline"]))

    assert {:ok, _} =
             ContractCall.command(ben, "crm.change_task_status", %{
               task_id: task.task_id,
               status: :done
             })

    {:ok, view, _} = live(ben, "/opportunities")
    view |> element("#preview-#{c.renewal}") |> render_click()

    for text <- ["Done", "member-ben", "2026-12-25"],
        do: assert(has_element?(view, "#follow-up-#{task.task_id}", text))

    view |> element("#preview-#{c.expansion}") |> render_click()
    refute has_element?(view, "#follow-up-#{task.task_id}")
    assert original == owners(c)
  end

  test "a denied or missing read and a deleted opportunity prevent creation", c do
    for reads <- [%{}, %{target(c) => false}, %{%{kind: :company, id: c.renewal} => true}] do
      evidence([target(c)], reads)
      assert {:error, _} = submit(c, fresh(c), @named, @source)
    end

    token = fresh(c)
    given("crm.delete_opportunity", %{opportunity_id: c.renewal})
    assert {:error, _} = submit(c, token, @fields)
    assert [] == ContractCall.rows(c.member, "crm.list_tasks")
  end

  test "link retries check a new link, grants and the current assignee against the receipt", c do
    deal = target(c)
    company = %{kind: :company, id: c.company}
    evidence([deal], %{deal => true})
    evidence([deal], %{})
    assert {:error, {:unlinked, pending, _}} = submit(c, fresh(c), @named, @source)
    id = pending.created_id
    given("crm.link_task", %{task_id: id, company_id: c.company})

    for reads <- [%{deal => true}, %{deal => true, company => false}] do
      evidence([company, deal], reads)
      assert {:error, {:unlinked, _, _}} = submit(c, pending.token, :retry, @source)
    end

    limited = signed_in(c.conn, "member-tim", without(["crm.link_task"]))
    assert {:error, _} = submit(%{c | member: limited}, pending.token, :retry, @source)
    given("crm.assign_task", %{task_id: id, assignee_id: "member-lee"})
    assert {:error, {:unlinked, _, _}} = submit(c, pending.token, :retry, @source)
    assert [%{opportunity_ids: []}] = ContractCall.rows(c.member, "crm.list_tasks")
    given("crm.assign_task", %{task_id: id, assignee_id: "member-ben"})
    evidence([company, deal], %{company => true, deal => true})
    assert {:ok, _} = submit(c, pending.token, :retry, @source)

    assert [%{task_id: ^id, opportunity_ids: [linked]}] =
             ContractCall.rows(c.member, "crm.list_tasks")

    assert linked == c.renewal
  end

  test "a lost creation reply and changed retry preserve the original keys and task", c do
    token = fresh(c)
    test = self()

    Hammox.expect(RecordCommandMock, :command, fn as, "crm.create_task", input, key ->
      send(test, {:create, key})
      ContractCall.command(as, "crm.create_task", input, key)
    end)

    Hammox.expect(RecordCommandMock, :command, fn _, "crm.link_task", params, key ->
      send(test, {:link, params, key})
      {:error, "Unavailable"}
    end)

    assert {:error, {:unlinked, _, _}} = submit(c, token, @fields)
    assert_received {:create, create}
    assert_received {:link, params, link}
    refute create == link

    Hammox.expect(RecordCommandMock, :command, fn as, "crm.create_task", input, ^create ->
      ContractCall.command(as, "crm.create_task", input, create)
    end)

    assert {:error, {:unlinked, pending, message}} =
             submit(c, token, %{@fields | "due" => "2026-12-26"})

    assert message =~ "Later changes were not saved"
    assert pending.created_id == params["task_id"]
    assert params["opportunity_id"] == c.renewal
    {:ok, view, _} = live(c.member, "/opportunities")
    view |> element("#preview-#{c.renewal}") |> render_click()
    render_hook(view, "recover-follow-up", %{submission: pending.token})
    view |> element("#preview-#{c.renewal}") |> render_click()
    refute has_element?(view, "#follow-up-form")
    assert [%{opportunity_ids: []}] = ContractCall.rows(c.member, "crm.list_tasks")

    Hammox.expect(RecordCommandMock, :command, fn as, "crm.link_task", ^params, ^link ->
      ContractCall.command(as, "crm.link_task", params, link)
    end)

    view |> element("#retry-follow-up") |> render_click()
    assert has_element?(view, "#follow-up-#{pending.created_id}", "2026-12-25")
  end

  test "a dropped link reply cannot restore a deliberate unlink", c do
    token = fresh(c)
    assert {:ok, _} = submit(c, token, @fields)
    assert [task] = ContractCall.rows(c.member, "crm.list_tasks")
    given("crm.unlink_task", %{task_id: task.task_id, opportunity_id: c.renewal})
    assert {:error, :removed} = submit(c, token, @fields)
    assert [%{opportunity_ids: []}] = ContractCall.rows(c.member, "crm.list_tasks")
  end

  test "a session ending after creation cannot link until the member signs in again", c do
    key = EhosContract.Auth.Session.session_key()
    session = Plug.Conn.get_session(c.member)

    Hammox.expect(RecordCommandMock, :command, fn as, "crm.create_task", input, create ->
      result = ContractCall.command(as, "crm.create_task", input, create)
      EhosContract.Auth.Testing.sign_out(session[key])
      result
    end)

    assert {:error, {:unlinked, pending, _}} = submit(c, fresh(c), @fields)
    member = signed_in(c.conn, "member-tim", without(["crm.create_task"]))
    assert [%{opportunity_ids: []}] = ContractCall.rows(member, "crm.list_tasks")
    Hammox.stub_with(RecordCommandMock, ContractCall)
    assert {:ok, _} = submit(%{c | member: member}, pending.token, :retry)
    assert [task] = ContractCall.rows(member, "crm.list_tasks")
    assert task.task_id == pending.created_id
    assert task.opportunity_ids == [c.renewal]
  end

  test "read-only members can review the exact task but cannot submit a forged creation", c do
    member = signed_in(c.conn, "reader", without(["crm.link_task"]))
    {:ok, view, _} = live(member, "/opportunities")
    view |> element("#preview-#{c.renewal}") |> render_click()
    assert has_element?(view, "#follow-up", c.renewal)
    refute has_element?(view, "#follow-up-form")
    limited = %{c | member: member}
    assert {:error, _} = submit(limited, fresh(limited), @fields)
    assert [] == ContractCall.rows(member, "crm.list_tasks")
  end

  defp target(c), do: %{kind: :opportunity, id: c.renewal}

  defp owners(c) do
    company = ContractCall.row(c.member, "crm.find_company", %{company_id: c.company})

    [
      company.account_owner_id
      | for(
          id <- [c.renewal, c.expansion],
          do: ContractCall.row(c.member, "crm.find_opportunity", %{opportunity_id: id}).owner_id
        )
    ]
  end

  defp fresh(c) do
    {:ok, actor} = ContractCall.actor(c.member)
    RecordSubmission.open(actor, :follow_up, target(c)).token
  end

  defp submit(c, token, params, source \\ :self, id \\ nil) do
    RecordSubmission.submit(
      c.member,
      :follow_up,
      %{kind: :opportunity, id: id || c.renewal},
      token,
      params,
      source
    )
  end

  defp evidence(links, reads) do
    Hammox.expect(FollowUpEvidenceMock, :fetch, fn "pilot", "member-ben", ^links ->
      %{environment: "pilot", subject: "member-ben", crm: true, reads: reads}
    end)
  end

  defp token(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#follow-up-form input[name=submission]")
    |> LazyHTML.attribute("value")
    |> hd()
  end
end
