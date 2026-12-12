defmodule CrmWeb.ActivitiesApiTest do
  use CrmWeb.ApiCase

  setup do
    token = member("member-tim")
    company = create(token, "crm.add_company", %{name: "Airbnb"}, "company_id")
    %{token: token, company: company}
  end

  test "an opportunity is created, changed, moved, given an owner, deleted and restored",
       %{token: token, company: company} do
    id =
      create(
        token,
        "crm.create_opportunity",
        %{
          name: "Renewal",
          company_id: company,
          amount: %{amount_micros: 5_000_000, currency_code: "EUR"}
        },
        "opportunity_id"
      )

    accepted(
      command(token, "crm.edit_opportunity", %{
        opportunity_id: id,
        name: "Renewal 2027",
        company_id: company
      })
    )

    accepted(command(token, "crm.move_opportunity", %{opportunity_id: id, stage: "proposal"}))

    assert %{"rejected" => "another_stage"} =
             json_response(
               command(token, "crm.move_opportunity", %{opportunity_id: id, stage: "proposal"}),
               422
             )

    accepted(
      command(token, "crm.assign_opportunity_owner", %{opportunity_id: id, owner_id: "member-tim"})
    )

    assert [%{"opportunity_id" => ^id, "owner_id" => "member-tim"}] =
             rows(
               query(token, "crm.list_opportunities", %{stage: "proposal", company_id: company})
             )

    accepted(command(token, "crm.delete_opportunity", %{opportunity_id: id}))
    accepted(command(token, "crm.restore_opportunity", %{opportunity_id: id}))

    assert %{"name" => "Renewal 2027"} =
             row(query(token, "crm.find_opportunity", %{opportunity_id: id}))
  end

  test "a note is written, changed, linked, unlinked, deleted and restored",
       %{token: token, company: company} do
    id =
      create(
        token,
        "crm.create_note",
        %{title: "Kick-off", body: %{markdown: "Went well."}},
        "note_id"
      )

    accepted(command(token, "crm.edit_note", %{note_id: id, title: "Kick-off call"}))
    accepted(command(token, "crm.link_note", %{note_id: id, company_id: company}))

    assert [%{"note_id" => ^id}] =
             rows(query(token, "crm.notes_of_record", %{record_id: company}))

    accepted(command(token, "crm.unlink_note", %{note_id: id, company_id: company}))
    assert [] = rows(query(token, "crm.notes_of_record", %{record_id: company}))

    accepted(command(token, "crm.delete_note", %{note_id: id}))
    assert [] = rows(query(token, "crm.list_notes", %{}))
    assert [%{"note_id" => ^id}] = rows(query(token, "crm.list_notes", %{in_trash: true}))
    accepted(command(token, "crm.restore_note", %{note_id: id}))
    assert %{"title" => "Kick-off call"} = row(query(token, "crm.find_note", %{note_id: id}))
  end

  test "a task is created, changed, done, reassigned, linked, unlinked, deleted and restored",
       %{token: token, company: company} do
    id =
      create(
        token,
        "crm.create_task",
        %{title: "Call Brian", assignee_id: "member-tim"},
        "task_id"
      )

    accepted(
      command(token, "crm.edit_task", %{
        task_id: id,
        title: "Call Brian",
        due_at: "2026-11-02T09:00:00Z"
      })
    )

    accepted(command(token, "crm.change_task_status", %{task_id: id, status: "done"}))
    accepted(command(token, "crm.assign_task", %{task_id: id, assignee_id: "member-ana"}))
    accepted(command(token, "crm.link_task", %{task_id: id, company_id: company}))

    assert [%{"task_id" => ^id, "status" => "done"}] =
             rows(query(token, "crm.tasks_of_record", %{record_id: company}))

    assert [%{"task_id" => ^id}] =
             rows(query(token, "crm.tasks_of_assignee", %{assignee_id: "member-ana"}))

    accepted(command(token, "crm.unlink_task", %{task_id: id, company_id: company}))
    assert [%{"task_id" => ^id}] = rows(query(token, "crm.list_tasks", %{status: "done"}))
    assert [] = rows(query(token, "crm.list_tasks", %{status: "todo"}))
    accepted(command(token, "crm.delete_task", %{task_id: id}))
    assert [%{"task_id" => ^id}] = rows(query(token, "crm.list_tasks", %{in_trash: true}))
    accepted(command(token, "crm.restore_task", %{task_id: id}))
    assert %{"assignee_id" => "member-ana"} = row(query(token, "crm.find_task", %{task_id: id}))
  end

  test "a company's timeline says what happened to it, and who did it",
       %{token: token, company: company} do
    note = create(token, "crm.create_note", %{title: "Kick-off"}, "note_id")
    accepted(command(token, "crm.link_note", %{note_id: note, company_id: company}))
    accepted(command(token, "crm.edit_company", %{company_id: company, name: "Airbnb, Inc."}))

    assert %{failing: []} = EhosContract.Testing.drain()

    assert [
             %{"name" => "company.details_changed", "workspace_member_id" => "member-tim"},
             %{"name" => "note.linked", "linked_record_id" => ^note},
             %{"name" => "company.added"}
           ] = rows(query(token, "crm.timeline", %{record_id: company}))
  end
end
