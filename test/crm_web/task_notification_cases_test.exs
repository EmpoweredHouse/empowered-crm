defmodule CrmWeb.TaskNotificationCasesTest do
  @moduledoc """
  Inputs for future in-app notifications. Test names and :expected_notifications
  tags describe the named actions in order, excluding fixture setup.
  Empty lists mean no expected recipients. Request keys are scoped to the actor.
  Future notification deduplication needs the source event identity because
  different actors can reuse a key. Assertions cover the existing
  event log, classifier and task page only. Nothing here delivers a notification.
  Clearing, workflow actors and resetting overdue eligibility await decisions.
  """
  use CrmWeb.ApiCase

  import Ecto.Query, only: [dynamic: 2]
  alias Crm.Tasks.{Deadline, StatusHistory, TaskPage}
  alias EhosContract.{Key, Store}

  @friday %{due_kind: "calendar_day", due_at: "2026-12-18T00:00:00Z"}
  @move "crm.change_task_status"

  for {actor, recipients} <- [{"anna", ["ben"]}, {"ben", []}] do
    @tag expected_notifications: [assigned: recipients]
    test "creation by #{actor} for Ben → #{inspect(recipients)}" do
      actor = unquote(actor)
      id = create(member(actor), "crm.create_task", %{assignee_id: "ben"}, "task_id")
      assert [created] = history(id)
      assert created.actor == "actor:" <> actor
      assert created.type == "crm.tasks.created"
      assert created.payload["assignee_id"] == "ben"
    end
  end

  for {actor, recipients} <- [{"anna", ["ben", "eve"]}, {"ben", ["eve"]}, {"eve", ["ben"]}] do
    @tag expected_notifications: [assigned: ["ben"], reassigned: recipients]
    test "Ben to Eve by #{actor} → #{inspect(recipients)} once despite same-actor retries" do
      token = member(unquote(actor))
      id = create(member("anna"), "crm.create_task", %{}, "task_id")
      accepted(command(member("anna"), "crm.assign_task", %{task_id: id, assignee_id: "ben"}))
      input = %{task_id: id, assignee_id: "eve"}
      key = Ecto.UUID.generate()
      accepted(command(token, "crm.assign_task", input, key))
      assert [created, previous, current] = original = history(id)
      assert created.payload["assignee_id"] == nil
      assert previous.type == "crm.tasks.assigned"
      assert previous.actor == "actor:anna"
      assert previous.payload["assignee_id"] == "ben"
      assert current.type == "crm.tasks.assigned"
      assert current.actor == "actor:" <> unquote(actor)
      assert current.payload["assignee_id"] == "eve"

      for retry <- [input, %{input | assignee_id: "max"}] do
        assert %{"duplicate" => true} =
                 json_response(command(token, "crm.assign_task", retry, key), 200)

        assert history(id) == original
        assert task(id).assignee_id == "eve"
      end
    end
  end

  @tag expected_notifications: [assigned: ["ben"], reassigned: []]
  test "Ben to Ben by Anna records a second assignment with no second expected notification" do
    anna = member("anna")
    id = create(anna, "crm.create_task", %{}, "task_id")
    input = %{task_id: id, assignee_id: "ben"}
    accepted(command(anna, "crm.assign_task", input))
    accepted(command(anna, "crm.assign_task", input))

    assert [created, previous, current] = history(id)
    assert created.payload["assignee_id"] == nil
    assert previous.type == "crm.tasks.assigned"
    assert current.type == "crm.tasks.assigned"
    assert previous.actor == "actor:anna"
    assert current.actor == "actor:anna"
    refute previous.id == current.id
    assert previous.payload["assignee_id"] == "ben"
    assert current.payload["assignee_id"] == previous.payload["assignee_id"]
    assert task(id).assignee_id == "ben"
  end

  @tag expected_notifications: [assigned: ["ben"], reassigned: ["ben", "eve"]]
  test "different actors using the same key make fresh assignments from unassigned to Ben to Eve" do
    anna = member("anna")
    id = create(anna, "crm.create_task", %{}, "task_id")
    key = Ecto.UUID.generate()
    first = command(anna, "crm.assign_task", %{task_id: id, assignee_id: "ben"}, key)
    second = command(member("max"), "crm.assign_task", %{task_id: id, assignee_id: "eve"}, key)
    assert %{"duplicate" => false} = json_response(first, 200)
    assert %{"duplicate" => false} = json_response(second, 200)

    assert [created, previous, current] = history(id)
    assert created.payload["assignee_id"] == nil
    assert previous.type == "crm.tasks.assigned"
    assert current.type == "crm.tasks.assigned"
    assert previous.actor == "actor:anna"
    assert current.actor == "actor:max"
    refute previous.id == current.id
    assert previous.payload["assignee_id"] == "ben"
    assert current.payload["assignee_id"] == "eve"
    assert task(id).assignee_id == "eve"
  end

  for {actor, recipients} <- [{"anna", ["ben"]}, {"ben", []}] do
    @tag expected_notifications: [text_edit: [], deadline_changed: recipients]
    test "text edit is silent, Friday to Saturday by #{actor} → #{inspect(recipients)}" do
      token = member(unquote(actor))
      id = assigned_task()
      edit = Map.merge(@friday, %{task_id: id, title: "Revised", body: %{markdown: "Details"}})
      accepted(command(token, "crm.edit_task", edit))
      saturday = "2026-12-19T00:00:00Z"
      accepted(command(token, "crm.edit_task", %{edit | due_at: saturday}))
      assert [created, text, changed] = history(id)
      assert created.payload["assignee_id"] == "ben"

      assert Map.take(created.payload, ~w(due_kind due_at)) ==
               Map.take(text.payload, ~w(due_kind due_at))

      assert text.payload["title"] == "Revised"
      assert text.payload["due_at"] == @friday.due_at
      assert changed.payload == %{text.payload | "due_at" => saturday}

      for event <- [text, changed] do
        assert event.type == "crm.tasks.edited"
        assert event.actor == "actor:" <> unquote(actor)
      end

      assert task(id).assignee_id == "ben"
    end
  end

  for prior <- [:todo, :in_progress], {actor, recipients} <- [{"anna", ["ben"]}, {"ben", []}] do
    @tag expected_notifications: [completed: recipients, reopened: recipients]
    test "completion and reopening to #{prior} by #{actor} → #{inspect(recipients)} each" do
      token = member(unquote(actor))
      prior = unquote(prior)

      id =
        create(
          member("anna"),
          "crm.create_task",
          %{assignee_id: "ben", status: to_string(prior)},
          "task_id"
        )

      before = history(id)
      assert task(id).status == prior
      accepted(command(token, @move, %{task_id: id, status: "done"}))
      done = task(id)
      assert done.status == :done

      assert %{last_open_status: ^prior, status_event_id: marker} =
               StatusHistory.verify(done, history(id))

      accepted(
        command(token, @move, %{
          task_id: id,
          status: to_string(prior),
          expected_status_event_id: marker
        })
      )

      assert [completion, reopening] = Enum.drop(history(id), length(before))
      assert completion.id == marker

      for {event, status} <- [{completion, "done"}, {reopening, to_string(prior)}] do
        assert event.type == "crm.tasks.status_changed"
        assert event.actor == "actor:" <> unquote(actor)
        assert event.payload == %{"task_id" => id, "status" => status}
      end

      assert %{status: ^prior, assignee_id: "ben"} = task(id)
    end
  end

  @tag expected_notifications: []
  test "ordinary In Progress, stale completion, invalid deadline and denied reassignment are silent" do
    anna = member("anna")
    id = assigned_task()
    [created] = history(id)
    accepted(command(anna, @move, %{task_id: id, status: "in_progress"}))
    assert [^created, move] = original = history(id)
    assert created.payload["status"] == "todo"
    assert move.payload["status"] == "in_progress"
    assert move.actor == "actor:anna"
    stale = %{task_id: id, status: "done", expected_status_event_id: created.id}

    assert %{"rejected" => "current_task_status"} =
             json_response(command(anna, @move, stale), 422)

    invalid = %{task_id: id, due_kind: "calendar_day"}

    assert %{"rejected" => "valid_task_deadline"} =
             json_response(command(anna, "crm.edit_task", invalid), 422)

    assert command(credential("reader", []), "crm.assign_task", %{task_id: id, assignee_id: "eve"}).status ==
             403

    assert history(id) == original
    assert %{status: :in_progress, assignee_id: "ben"} = task(id)
  end

  @tag expected_notifications: [overdue: ["ben"]]
  test "one Friday deadline crosses Warsaw midnight once, repeated checks and Done are silent" do
    id = assigned_task()
    open = task(id)
    assert open.assignee_id == "ben"

    windows =
      Enum.map(
        [~U[2026-12-18 22:59:59Z], ~U[2026-12-18 23:00:00Z], ~U[2026-12-19 08:00:00Z]],
        &Deadline.window/1
      )

    assert Enum.map(windows, &Deadline.classify(open, &1)) == [:today, :overdue, :overdue]
    accepted(command(member("ben"), @move, %{task_id: id, status: "done"}))
    done = task(id)
    assert done.due_at == open.due_at
    assert Enum.map(windows, &Deadline.classify(done, &1)) == [:done, :done, :done]
    assert [_, %{type: "crm.tasks.status_changed"}] = history(id)
  end

  @tag expected_notifications: [access_lost: ["ben"], access_restored: ["ben"]]
  @tag restricted_presentation: "Restricted task and deadline only, including earlier notices"
  test "Ben loses and regains access once each, outages withhold content without confirming a change" do
    anna = member("anna")
    id = assigned_task()
    deal = create(anna, "crm.create_opportunity", %{owner_id: "anna"}, "opportunity_id")
    accepted(command(anna, "crm.link_task", %{task_id: id, opportunity_id: deal}))
    original = history(id)
    readable = dynamic([_], fragment("'readable'"))
    unavailable = dynamic([_], fragment("'unavailable'"))
    restricted = dynamic([_], fragment("'restricted'"))

    assert %{items: [%{task_id: ^id, title: "Private renewal"}], restricted_items: []} =
             visible = page(readable)

    assert page(unavailable) == nil
    assert page(readable) == visible

    assert %{items: [], mine_count: 1, overdue_count: 1, restricted_count: 1} =
             hidden = page(restricted)

    assert hidden.restricted_items == [
             %Crm.Domain.Values.RestrictedTaskPageItem{
               due_kind: :calendar_day,
               due_at: ~U[2026-12-18 00:00:00Z],
               owner_name: nil
             }
           ]

    model = EhosContract.Model.fetch(Crm.Contracts.Tasks)
    fields = Enum.find(model.read_models, &(&1.name == :task_page)).fields
    wire = EhosContract.Codec.encode(fields, hidden, EhosContract.Codec.values(model.domain))
    encoded = Jason.encode!(wire)
    for private <- [id, deal, "Private renewal", "Private terms"], do: refute(encoded =~ private)

    assert page(unavailable) == nil
    assert page(restricted) == hidden
    assert page(readable) == visible
    assert history(id) == original
    assert %{assignee_id: "ben", opportunity_ids: [^deal]} = task(id)
  end

  defp page(decision) do
    params = %{
      view: :mine,
      page: 1,
      page_size: 1,
      sort: :due,
      dir: :asc,
      status: nil,
      q: "",
      trash: false
    }

    TaskPage.read(params, "ben", Deadline.window(~U[2026-12-19 08:00:00Z]), decision)
  end

  defp assigned_task do
    create(
      member("anna"),
      "crm.create_task",
      Map.merge(@friday, %{
        assignee_id: "ben",
        title: "Private renewal",
        body: %{markdown: "Private terms"}
      }),
      "task_id"
    )
  end

  defp task(id) do
    actor = EhosContract.Actor.credential("ben", CrmWeb.LiveCase.member_capabilities())
    CrmWeb.ContractCall.row(actor, "crm.find_task", %{task_id: id})
  end

  defp history(id), do: Store.read_stream(Crm.Repo, Key.stream(:task, [id]))
end
