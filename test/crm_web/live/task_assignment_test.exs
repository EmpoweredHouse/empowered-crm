Hammox.defmock(CrmWeb.TaskAssignmentEvidenceMock, for: Crm.Tasks.Eligibility.Evidence)

defmodule CrmWeb.TaskAssignmentTest do
  use CrmWeb.LiveCase

  alias CrmWeb.{ContractCall, TaskAssignment, TaskAssignmentEvidenceMock}
  alias EhosContract.Auth.Session

  @source {"pilot", TaskAssignmentEvidenceMock}
  @ben "member-ben"

  setup %{conn: conn} do
    id = given("crm.create_task", %{title: "Follow up", assignee_id: "member-ana"}, :task_id)
    %{member: signed_in(conn), id: id, path: ~p"/tasks/#{id}"}
  end

  test "an unknown, malformed or missing choice never clears the assignee", context do
    {:ok, view, _} = live(context.member, context.path)
    before = event_count()
    token = submission(view, "#assign-none")

    for params <- [%{"to" => "ben"}, %{"to" => ""}, %{"to" => nil}, %{"to" => ["me"]}, %{}] do
      render_click(view, "assign", Map.put(params, "submission", token))
      assert event_count() == before
      assert has_element?(view, "#task-assignee", "member-ana")
      assert task(context).assignee_id == "member-ana"
    end
  end

  test "self and clear work without a deadline and only the original retry is confirmed",
       context do
    {:ok, view, _} = live(context.member, context.path)
    before = event_count()
    token = submission(view, "#assign-me")
    view |> element("#assign-me") |> render_click()
    assert has_element?(view, "#task-assignee", "member-tim")
    assert task(context).due_at == nil
    assert event_count() == before + 1

    {:ok, retry, _} = live(context.member, context.path)
    assert event_count() == before + 1

    assert render_click(retry, "assign", %{to: "me", submission: token}) =~
             "Earlier assignment confirmed"

    assert render_click(retry, "assign", %{to: "nobody", submission: token}) =~
             "Choose an available assignment"

    assert task(context).assignee_id == "member-tim"
    assert event_count() == before + 1

    retry |> element("#assign-none") |> render_click()
    assert has_element?(retry, "#task-assignee", "Nobody")

    assert render_click(retry, "assign", %{to: "me", submission: token}) =~
             "Earlier assignment confirmed"

    assert task(context).assignee_id == nil
    assert event_count() == before + 2
  end

  test "recovery is read-only and accepts only this member's choice on this task", context do
    {:ok, view, _} = live(context.member, context.path)
    {:ok, colleague, _} = live(signed_in(context.conn, @ben), context.path)
    other = given("crm.create_task", %{title: "Other", assignee_id: @ben}, :task_id)
    {:ok, different, _} = live(context.member, ~p"/tasks/#{other}")
    before = event_count()

    token = submission(view, "#assign-none")

    for invalid <- [
          "",
          "invalid",
          submission(colleague, "#assign-me"),
          submission(different, "#assign-me")
        ] do
      render_hook(view, "recover_assignment", %{submission: invalid})
      refute has_element?(view, "#retry-assignment, #assign-me, #assign-none")
      view |> element("#dismiss-assignment") |> render_click()
    end

    render_hook(view, "recover_assignment", %{submission: token})
    assert has_element?(view, "#retry-assignment", "Retry clearing assignee")
    refute has_element?(view, "#assign-me, #assign-none")
    assert event_count() == before

    view |> element("#retry-assignment") |> render_click()
    assert has_element?(view, "#task-assignee", "Nobody")
    assert event_count() == before + 1
  end

  test "a missing grant, another member, another task or an ended session cannot reuse a button",
       context do
    {:ok, view, _} = live(context.member, context.path)
    params = %{to: "nobody", submission: submission(view, "#assign-none")}
    other = given("crm.create_task", %{title: "Other", assignee_id: @ben}, :task_id)
    limited = signed_in(context.conn, "member-tim", without(["crm.assign_task"]))
    {:ok, denied, _} = live(limited, context.path)
    refute has_element?(denied, "#assign-me, #assign-none")
    {:ok, colleague, _} = live(signed_in(context.conn, @ben), context.path)
    {:ok, different, _} = live(context.member, ~p"/tasks/#{other}")
    before = event_count()
    for page <- [denied, colleague, different], do: render_click(page, "assign", params)
    assert task(context).assignee_id == "member-ana"
    sign_out(get_session(context.member, Session.session_key()))
    assert render_click(view, "assign", params) =~ "Sign in again"
    assert event_count() == before
  end

  test "an expired button cannot clear the task", context do
    {:ok, view, _} = live(context.member, context.path)
    salt = "task assignment v1"

    {:ok, payload} =
      Phoenix.Token.decrypt(CrmWeb.Endpoint, salt, submission(view, "#assign-none"))

    expired = Phoenix.Token.encrypt(CrmWeb.Endpoint, salt, payload, signed_at: 1)
    before = event_count()

    assert render_click(view, "assign", %{to: "nobody", submission: expired}) =~
             "Choose an available assignment"

    assert event_count() == before
    assert task(context).assignee_id == "member-ana"
  end

  test "a task trashed after display cannot be reassigned", context do
    {:ok, view, _} = live(context.member, context.path)
    given("crm.delete_task", %{task_id: context.id})
    before = event_count()
    view |> element("#assign-none") |> render_click()
    assert event_count() == before
    assert task(context).assignee_id == "member-ana"
    {:ok, trash, _} = live(context.member, context.path)
    refute has_element?(trash, "#assign-me, #assign-none")
  end

  describe "recipient checks" do
    setup context do
      company = given("crm.add_company", %{name: "Studio"}, :company_id)

      deal =
        given("crm.create_opportunity", %{name: "Renewal", company_id: company}, :opportunity_id)

      given("crm.assign_account_owner", %{company_id: company, account_owner_id: "owner"})
      given("crm.assign_opportunity_owner", %{opportunity_id: deal, owner_id: "seller"})
      given("crm.link_task", %{task_id: context.id, company_id: company})
      %{company: %{kind: :company, id: company}, renewal: %{kind: :opportunity, id: deal}}
    end

    test "company access cannot substitute for an intended renewal with the same ID", context do
      company = context.company
      renewal = %{kind: :opportunity, id: company.id}
      before = event_count()
      for _ <- 1..2, do: evidence(@ben, [company, renewal], %{company => true, renewal => false})
      assert candidates(context, [@ben], [renewal]) == {:ok, []}
      assert delegate(context, [renewal]) == :ineligible
      assert event_count() == before
      assert task(context).assignee_id == "member-ana"
    end

    test "a new link, revoked reads and incomplete evidence withhold assignment until a fresh retry",
         context do
      %{company: company, renewal: renewal} = context
      evidence(@ben, [company], %{company => true})
      assert candidates(context, [@ben], []) == {:ok, [@ben]}
      given("crm.link_task", %{task_id: context.id, opportunity_id: renewal.id})
      before = event_count()
      original = task(context)
      links = [company, renewal]
      allowed = %{company => true, renewal => true}
      evidence(@ben, links, %{allowed | renewal => false})
      assert delegate(context, []) == :ineligible
      evidence(@ben, links, allowed)
      assert candidates(context, [@ben], []) == {:ok, [@ben]}
      evidence(@ben, links, %{allowed | company => false})
      assert delegate(context, []) == :ineligible
      evidence(@ben, links, %{company => false})
      assert delegate(context, []) == :unverifiable
      assert task(context) == original
      assert event_count() == before
      evidence(@ben, links, allowed)
      assert {:ok, _} = delegate(context, [])
      assert event_count() == before + 1
      saved = task(context)
      assert saved == %{original | assignee_id: @ben, changed_at: saved.changed_at}
      {:ok, reader, _} = live(signed_in(context.conn, @ben), context.path)
      assert has_element?(reader, "#task-assignee", @ben)

      assert ContractCall.row(context.member, "crm.find_company", %{company_id: company.id}).account_owner_id ==
               "owner"

      assert ContractCall.row(context.member, "crm.find_opportunity", %{
               opportunity_id: renewal.id
             }).owner_id == "seller"
    end

    test "unreadable tasks and missing CRM evidence cannot authorize a choice", context do
      limited = signed_in(context.conn, "member-tim", without(["crm.find_task"]))
      unreadable = %{context | member: limited}
      before = event_count()
      assert candidates(unreadable, [@ben], []) == :unverifiable
      assert delegate(unreadable, []) == :unverifiable

      Hammox.expect(TaskAssignmentEvidenceMock, :fetch, fn "pilot", @ben, [_] -> :unverifiable end)

      assert delegate(context, []) == :unverifiable
      assert event_count() == before
    end

    test "oversized pages and partial answers never expose a partial selection", context do
      company = context.company
      before = event_count()
      assert candidates(context, List.duplicate(@ben, 21), []) == :unverifiable
      evidence(@ben, [company], %{company => true})
      evidence("other", [company], %{})
      assert candidates(context, [@ben, "other"], []) == :unverifiable
      assert event_count() == before
    end
  end

  defp candidates(context, subjects, intended),
    do: TaskAssignment.candidates(context.member, context.id, @source, subjects, intended)

  defp delegate(context, intended) do
    with :eligible <- TaskAssignment.check(context.member, context.id, @source, @ben, intended) do
      ContractCall.command(context.member, "crm.assign_task", %{
        task_id: context.id,
        assignee_id: @ben
      })
    end
  end

  defp evidence(subject, links, reads) do
    Hammox.expect(TaskAssignmentEvidenceMock, :fetch, fn "pilot", ^subject, ^links ->
      %{environment: "pilot", subject: subject, crm: true, reads: reads}
    end)
  end

  defp submission(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("phx-value-submission")
    |> List.first()
  end

  defp task(context),
    do: ContractCall.row(context.member, "crm.find_task", %{task_id: context.id})

  defp event_count, do: Crm.Repo.aggregate("ehos_contract_events", :count)
end
