defmodule CrmWeb.RecordTaskLiveTest do
  use CrmWeb.LiveCase

  alias CrmWeb.{ContractCall, RecordCommandMock, RecordSubmission}
  alias EhosContract.Auth.{Session, Testing}

  setup %{conn: conn} do
    id = given("crm.add_company", %{name: "Harbor Studio"}, :company_id)
    %{member: signed_in(conn), path: ~p"/companies/#{id}", record: %{kind: :company, id: id}}
  end

  test "a repeated submit creates and links just one task and the next form starts fresh",
       context do
    view = tasks(context.member, context.path)
    token = submission(view)
    submit(view, token)
    submit(view, token)
    assert [task] = ContractCall.rows(context.member, "crm.list_tasks")
    assert has_element?(view, "#record-task-#{task.task_id}")
    refute submission(view) == token
    submit(view, submission(view))
    assert [_, _] = ContractCall.rows(context.member, "crm.list_tasks")
  end

  test "a lost reply recovers the original keys without writing on mount", context do
    view = tasks(context.member, context.path)
    token = submission(view)
    submit(view, token)
    assert [task] = ContractCall.rows(context.member, "crm.list_tasks")

    recovered = reconnect(context.member, context.path, token)
    assert has_element?(recovered, "#task-unconfirmed", "edits here won’t update it")
    assert submission(recovered) == token
    recovered |> form("#add-task", task: %{title: "Changed"}) |> render_submit()
    assert [^task] = ContractCall.rows(context.member, "crm.list_tasks")
    assert has_element?(recovered, "#record-task-#{task.task_id}", "Confirm renewal")
    refute has_element?(recovered, "#task-unconfirmed")
    assert has_element?(recovered, "#task-unlinked", "Later changes were not saved")
    refute has_element?(recovered, "#add-task")
    recovered |> element("#retry-task-link") |> render_click()
    assert [^task] = ContractCall.rows(context.member, "crm.list_tasks")
  end

  test "a changed retry after link refusal recovers only the original link", context do
    view = tasks(context.member, context.path)
    token = submission(view)
    mock_refusal()
    submit(view, token)
    assert_received {:link, params, key}
    recovered = reconnect(context.member, context.path, token)
    Hammox.expect(RecordCommandMock, :command, &ContractCall.command/4)
    mock_retry(params, key)

    recovered
    |> form("#add-task", task: %{due: "2026-12-19", title: "Confirm renewal"})
    |> render_submit()

    assert has_element?(recovered, "#task-unlinked", "Later changes were not saved")
    refute has_element?(recovered, "#add-task")
    assert_push_event recovered, "record-submission", %{previous: ^token, pending: pending}
    assert [%{company_ids: []}] = ContractCall.rows(context.member, "crm.list_tasks")

    reconnect(context.member, context.path, pending)
    |> element("#retry-task-link")
    |> render_click()

    assert [task] = ContractCall.rows(context.member, "crm.list_tasks")
    assert task.task_id == params["task_id"]
    assert task.company_ids == [context.record.id]
    assert is_nil(task.due_at)
  end

  test "lost creation reply and revoked create grant offer manual recovery", context do
    view = tasks(context.member, context.path)
    token = submission(view)
    mock_refusal()
    submit(view, token)
    assert_received {:link, _, _}

    limited = signed_in(context.conn, "member-tim", without(["crm.create_task"]))
    restored = reconnect(limited, context.path, token)
    refute has_element?(restored, "#add-task")
    assert has_element?(restored, "#task-recovery-help", "Check Tasks")
    submit(restored, token)
    assert [task] = ContractCall.rows(limited, "crm.list_tasks")
    assert task.company_ids == []
  end

  test "an expired submission cannot issue a command", context do
    token = submission(tasks(context.member, context.path))
    {:ok, state} = Phoenix.Token.decrypt(CrmWeb.Endpoint, "record submission v1", token)
    expired = Phoenix.Token.encrypt(CrmWeb.Endpoint, "record submission v1", state, signed_at: 1)

    assert {:error, "This submission is no longer valid."} =
             RecordSubmission.submit(
               get_session(context.member),
               :task,
               context.record,
               expired,
               %{"title" => "Call"}
             )

    assert ContractCall.rows(context.member, "crm.list_tasks") == []
  end

  test "a lost refusal recovers the first creation receipt before linking", context do
    view = tasks(context.member, context.path)
    token = submission(view)
    mock_refusal()
    submit(view, token)
    assert_received {:link, params, key}
    assert [created] = ContractCall.rows(context.member, "crm.list_tasks")

    recovered = reconnect(context.member, context.path, token)
    Hammox.expect(RecordCommandMock, :command, &ContractCall.command/4)
    mock_retry(params, key)
    submit(recovered, token)
    assert [linked] = ContractCall.rows(context.member, "crm.list_tasks")
    assert linked.task_id == created.task_id
    assert linked.company_ids == [context.record.id]
  end

  for kind <- [:company, :person, :opportunity] do
    test "#{kind} keeps the created identity and retries only the refused link after reconnect",
         context do
      {path, record} = target(unquote(kind), context)
      view = tasks(context.member, path)
      token = submission(view)
      mock_refusal()
      submit(view, token)
      assert [task] = ContractCall.rows(context.member, "crm.list_tasks")
      assert has_element?(view, "#task-unlinked a[href='/tasks/#{task.task_id}']")
      assert has_element?(view, "#task-unlinked", "Link refused")
      refute has_element?(view, "#add-task")
      assert_push_event view, "record-submission", %{previous: ^token, pending: pending}
      assert_received {:link, params, key}
      assert params == %{"task_id" => task.task_id, "#{record.kind}_id" => record.id}
      submit(view, token)

      assert ContractCall.rows(context.member, "crm.tasks_of_record", %{record_id: record.id}) ==
               []

      recovered = reconnect(context.member, path, pending)
      assert has_element?(recovered, "#retry-task-link")
      mock_retry(params, key)

      recovered
      |> element("#retry-task-link")
      |> render_click(%{"task_id" => "other", "person_id" => "other"})

      assert has_element?(recovered, "#record-task-#{task.task_id}")
      refute has_element?(recovered, "#retry-task-link")
      assert has_element?(recovered, "#add-task")
      assert [linked] = ContractCall.rows(context.member, "crm.list_tasks")
      assert linked.task_id == task.task_id
      assert Map.fetch!(linked, :"#{record.kind}_ids") == [record.id]

      # Losing the retry reply must not undo a subsequent deliberate unlink.
      given("crm.unlink_task", params)
      reconnect(context.member, path, pending) |> element("#retry-task-link") |> render_click()

      assert ContractCall.rows(context.member, "crm.tasks_of_record", %{record_id: record.id}) ==
               []
    end
  end

  test "both grants are required even on a forged submit", context do
    token = submission(tasks(context.member, context.path))

    for grant <- ~w(crm.create_task crm.link_task) do
      limited = signed_in(context.conn, "member-tim", without([grant]))
      view = reconnect(limited, context.path, token)
      refute has_element?(view, "#add-task")
      submit(view, token)

      assert {:error, "Your roles do not let you do this."} =
               RecordSubmission.submit(get_session(limited), :task, context.record, token, %{
                 "title" => "Call"
               })
    end

    assert ContractCall.rows(context.member, "crm.list_tasks") == []
  end

  test "a forged token, another actor, operation or record cannot redirect a submission",
       context do
    view = tasks(context.member, context.path)
    token = submission(view)
    submit(view, token <> "invalid")
    submit(view, nil)
    session = get_session(context.member)
    other = signed_in(context.conn, "member-ann")

    for {as, operation, record, key} <- [
          {session, :task, %{context.record | id: Ecto.UUID.generate()}, token},
          {session, :task, %{context.record | kind: :person}, token},
          {session, :task, context.record, "invalid"},
          {session, :note, context.record, token},
          {get_session(other), :task, context.record, token}
        ] do
      assert {:error, "This submission is no longer valid."} =
               RecordSubmission.submit(as, operation, record, key, %{"title" => "Call"})
    end

    assert ContractCall.rows(context.member, "crm.list_tasks") == []
  end

  test "the link rechecks the session and a lost link grant cannot be bypassed by retry",
       context do
    view = tasks(context.member, context.path)
    token = submission(view)
    mock_end_session_after_creation()
    submit(view, token)
    assert has_element?(view, "#task-unlinked", "sign-in has ended")
    assert_push_event view, "record-submission", %{pending: pending}

    limited = signed_in(context.conn, "member-tim", without(["crm.link_task"]))
    restored = reconnect(limited, context.path, pending)
    assert has_element?(restored, "#task-unlinked")
    refute has_element?(restored, "#retry-task-link")
    render_click(restored, "retry_task_link", %{"submission" => pending})

    assert ContractCall.rows(limited, "crm.tasks_of_record", %{record_id: context.record.id}) ==
             []

    assert [_] = ContractCall.rows(limited, "crm.list_tasks")
  end

  defp target(:company, context), do: {context.path, context.record}

  defp target(:person, _) do
    id = given("crm.add_person", %{name: %{first_name: "Sam"}}, :person_id)
    {~p"/people/#{id}", %{kind: :person, id: id}}
  end

  defp target(:opportunity, _) do
    id = given("crm.create_opportunity", %{name: "Renewal"}, :opportunity_id)
    {~p"/opportunities/#{id}", %{kind: :opportunity, id: id}}
  end

  defp tasks(member, path) do
    {:ok, view, _} = live(member, path)
    view |> element("#tab-tasks") |> render_click()
    view
  end

  defp reconnect(member, path, token) do
    {:ok, view, _} = live(put_connect_params(member, %{"task_submission" => token}), path)
    view
  end

  defp submission(view) do
    [value] =
      view
      |> element("#add-task input[name=submission]")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("input")
      |> LazyHTML.attribute("value")

    value
  end

  defp submit(view, token) do
    render_submit(view, "add_task", %{
      "task" => %{"title" => "Confirm renewal"},
      "submission" => token
    })
  end

  defp mock_refusal do
    test = self()
    Hammox.expect(RecordCommandMock, :command, &ContractCall.command/4)

    Hammox.expect(RecordCommandMock, :command, fn _, "crm.link_task", params, key ->
      send(test, {:link, params, key})
      {:error, "Link refused"}
    end)
  end

  defp mock_retry(params, key) do
    Hammox.expect(RecordCommandMock, :command, fn as, "crm.link_task", ^params, ^key ->
      ContractCall.command(as, "crm.link_task", params, key)
    end)
    |> Hammox.stub_with(ContractCall)
  end

  defp mock_end_session_after_creation do
    Hammox.expect(RecordCommandMock, :command, fn as, "crm.create_task", params, key ->
      result = ContractCall.command(as, "crm.create_task", params, key)
      Testing.sign_out(as[Session.session_key()])
      result
    end)
    |> Hammox.stub_with(ContractCall)
  end
end
