defmodule CrmWeb.RecordNoteLiveTest do
  use CrmWeb.LiveCase

  alias CrmWeb.{ContractCall, RecordCommandMock, RecordSubmission}

  setup %{conn: conn} do
    id = given("crm.add_company", %{name: "Harbor Studio"}, :company_id)
    %{member: signed_in(conn), path: ~p"/companies/#{id}", record: %{kind: :company, id: id}}
  end

  test "double submit and replay after a lost reply leave one linked note and its neighbor intact",
       context do
    given("crm.create_note", %{title: "Unrelated"}, :note_id)
    assert [other] = ContractCall.rows(context.member, "crm.list_notes")
    view = notes(context)
    token = submission(view)
    submit(view, token)
    submit(view, token)
    assert [note] = linked(context)
    refute submission(view) == token

    recovered = reconnect(context, token)
    assert has_element?(recovered, "#note-unconfirmed")
    assert submission(recovered) == token
    submit(recovered, token)
    assert [^note] = linked(context)
    assert_push_event recovered, "record-submission", %{previous: ^token, pending: nil}
    assert [_, _] = rows = ContractCall.rows(context.member, "crm.list_notes")
    assert other in rows
    refute submission(recovered) == token
  end

  for kind <- [:person, :opportunity] do
    test "#{kind} recovers a lost reply without a second note", context do
      {path, record} = target(unquote(kind))
      context = %{context | path: path, record: record}
      view = notes(context)
      token = submission(view)
      submit(view, token)
      assert [note] = linked(context)
      submit(reconnect(context, token), token)
      assert [^note] = linked(context)
      assert [_] = ContractCall.rows(context.member, "crm.list_notes")
    end
  end

  test "a refusal keeps the original title, body and submission for correction", context do
    view = notes(context)
    token = submission(view)

    Hammox.expect(RecordCommandMock, :command, fn _, "crm.create_note", _, _ ->
      {:error, "Try again"}
    end)
    |> Hammox.stub_with(ContractCall)

    submit(view, token)
    assert has_element?(view, "#tab-panel-notes [role=alert]", "Try again")
    assert_push_event view, "record-submission", %{previous: ^token, pending: nil}
    assert has_element?(view, "#note_title[value=Renewal]")
    assert has_element?(view, "#note_body", "Confirm on Friday")
    assert submission(view) == token
    assert ContractCall.rows(context.member, "crm.list_notes") == []
    submit(view, token)
    assert [note] = linked(context)
    assert note.title == "Renewal"
  end

  test "a refusal during recovery preserves the original pending submission", context do
    token = submission(notes(context))
    recovered = reconnect(context, token)

    Hammox.expect(RecordCommandMock, :command, fn _, "crm.create_note", _, _ ->
      {:error, "Try again"}
    end)
    |> Hammox.stub_with(ContractCall)

    submit(recovered, token)
    assert has_element?(recovered, "#note-unconfirmed")
    assert submission(recovered) == token
    refute_push_event recovered, "record-submission", %{pending: nil}
  end

  test "a lost link refusal reuses the saved note and link key, then retries just the link",
       context do
    view = notes(context)
    token = submission(view)
    test = self()
    Hammox.expect(RecordCommandMock, :command, &ContractCall.command/4)

    Hammox.expect(RecordCommandMock, :command, fn _, "crm.link_note", params, key ->
      send(test, {:link, params, key})
      {:error, "Link refused"}
    end)

    submit(view, token)
    assert_received {:link, params, key}
    assert [note] = ContractCall.rows(context.member, "crm.list_notes")
    assert params == %{"company_id" => context.record.id, "note_id" => note.note_id}
    assert linked(context) == []

    recovered = reconnect(context, token)
    Hammox.expect(RecordCommandMock, :command, &ContractCall.command/4)

    Hammox.expect(RecordCommandMock, :command, fn _, "crm.link_note", ^params, ^key ->
      {:error, "Link refused"}
    end)

    submit(recovered, token)
    assert has_element?(recovered, "#note-unlinked a[href='/notes/#{note.note_id}']")
    assert has_element?(recovered, "#note-unlinked", "Link refused")
    refute has_element?(recovered, "#add-note")
    assert_push_event recovered, "record-submission", %{previous: ^token, pending: pending}

    link_only = signed_in(context.conn, "member-tim", without(["crm.create_note"]))
    retry = reconnect(%{context | member: link_only}, pending)

    Hammox.expect(RecordCommandMock, :command, fn as, "crm.link_note", ^params, ^key ->
      ContractCall.command(as, "crm.link_note", params, key)
    end)

    retry
    |> element("#retry-note-link")
    |> render_click(%{"note_id" => "other", "person_id" => "other"})

    assert has_element?(retry, "#record-note-#{note.note_id}")
    refute has_element?(retry, "#retry-note-link")
    assert [saved] = ContractCall.rows(context.member, "crm.list_notes")
    assert saved.note_id == note.note_id
    assert saved.company_ids == [context.record.id]
  end

  test "both submissions survive a reconnect and completing one preserves the other", context do
    note = submission(notes(context))
    task = RecordSubmission.open(%{subject: "member-tim"}, :task, context.record).token

    params = %{
      "task_submission" => task,
      "note_submission" => note,
      "active_submission" => "note"
    }

    {:ok, view, _} = live(put_connect_params(context.member, params), context.path)
    assert submission(view) == note
    submit(view, note)
    view |> element("#tab-tasks") |> render_click()
    assert has_element?(view, "#task-unconfirmed")
    assert has_element?(view, "#add-task input[name=submission][value='#{task}']")
    view |> form("#add-task", task: %{title: "Confirm date"}) |> render_submit()
    assert [_] = linked(context)

    assert [_] =
             ContractCall.rows(context.member, "crm.tasks_of_record", %{
               record_id: context.record.id
             })
  end

  test "a forged submit with either grant missing cannot create a note", context do
    token = submission(notes(context))

    for grant <- ~w(crm.create_note crm.link_note) do
      limited = signed_in(context.conn, "member-tim", without([grant]))
      view = reconnect(%{context | member: limited}, token)
      refute has_element?(view, "#add-note")
      submit(view, token)
    end

    assert ContractCall.rows(context.member, "crm.list_notes") == []
  end

  test "LiveView logs redact note fields and submission tokens" do
    params = %{
      "note" => %{"title" => "Renewal", "body" => "Confirm on Friday"},
      "task" => %{"title" => "Call", "due" => "2026-12-12"},
      "note_id" => "note-1",
      "task_id" => "task-1",
      "submission" => "opaque"
    }

    assert Phoenix.Logger.filter_values(params) == %{
             "note" => %{"title" => "[FILTERED]", "body" => "[FILTERED]"},
             "task" => %{"title" => "[FILTERED]", "due" => "[FILTERED]"},
             "note_id" => "note-1",
             "task_id" => "task-1",
             "submission" => "[FILTERED]"
           }
  end

  defp target(:person) do
    id = given("crm.add_person", %{name: %{first_name: "Sam"}}, :person_id)
    {~p"/people/#{id}", %{kind: :person, id: id}}
  end

  defp target(:opportunity) do
    id = given("crm.create_opportunity", %{name: "Renewal"}, :opportunity_id)
    {~p"/opportunities/#{id}", %{kind: :opportunity, id: id}}
  end

  defp linked(context),
    do: ContractCall.rows(context.member, "crm.notes_of_record", %{record_id: context.record.id})

  defp notes(context) do
    {:ok, view, _} = live(context.member, context.path)
    view |> element("#tab-notes") |> render_click()
    view
  end

  defp reconnect(context, token) do
    {:ok, view, _} =
      live(put_connect_params(context.member, %{"note_submission" => token}), context.path)

    view
  end

  defp submission(view) do
    [value] =
      view
      |> element("#add-note")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("input[name=submission]")
      |> LazyHTML.attribute("value")

    value
  end

  defp submit(view, token) do
    render_submit(view, "add_note", %{
      "note" => %{"title" => "Renewal", "body" => "Confirm on Friday"},
      "submission" => token
    })
  end
end
