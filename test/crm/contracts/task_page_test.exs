defmodule Crm.Contracts.TaskPageTest do
  use ExUnit.Case, async: true

  alias Crm.Contracts.Tasks
  alias EhosContract.{Actor, Model}

  test "only members can request a page and the caller cannot supply identity, time or access" do
    assert Model.capabilities(Tasks)["crm.page_tasks"] ==
             %{kind: :query, name: :page_tasks, roles: ["crm.member"], scope: nil}

    assert %{
             by: [:member],
             reads: :task_page,
             returns: :one,
             params: params,
             constraints: [%{name: :restricted_assignments}]
           } =
             Enum.find(Model.fetch(Tasks).queries, &(&1.name == :page_tasks))

    assert Enum.all?(params, & &1.optional)

    assert Map.new(params, &{&1.name, &1.type}) == %{
             view: {:enum, [:all, :mine, :unassigned, :overdue, :done]},
             status: :task_status,
             q: :string,
             sort: {:enum, [:title, :status, :due, :assignee]},
             dir: {:enum, [:asc, :desc]},
             page: :integer,
             page_size: :integer,
             in_trash: :boolean
           }
  end

  test "one computed page carries full totals even when both lists are empty" do
    page = Enum.find(Model.fetch(Tasks).read_models, &(&1.name == :task_page))
    assert %{projects: [], fields: fields} = page
    refute Map.has_key?(page, :table)
    assert Enum.all?(fields, &(not &1.optional))

    assert Map.new(fields, &{&1.name, &1.type}) == %{
             as_of: :timestamp,
             page: :integer,
             page_size: :integer,
             total: :integer,
             items: {:list, :task_page_item},
             restricted_items: {:list, :restricted_task_page_item},
             restricted_count: :integer,
             all_count: :integer,
             mine_count: :integer,
             unassigned_count: :integer,
             overdue_count: :integer,
             done_count: :integer,
             due_overdue_count: :integer,
             due_today_count: :integer,
             due_next_seven_days_count: :integer,
             due_later_count: :integer,
             due_undated_count: :integer,
             due_done_count: :integer,
             status_todo_count: :integer,
             status_in_progress_count: :integer,
             status_done_count: :integer
           }
  end

  test "readable items identify the task and its deadline group" do
    assert item_fields(:task_page_item) == %{
             task_id: {:id, false, nil},
             title: {:string, true, nil},
             status: {:task_status, false, nil},
             assignee_id: {:id, true, :workspace_member},
             due_at: {:timestamp, true, nil},
             due_kind: {{:enum, [:calendar_day, :instant]}, true, nil},
             due_group:
               {{:enum, [:overdue, :today, :next_seven_days, :later, :undated, :done]}, false,
                nil}
           }
  end

  test "restricted items permit only a deadline and an authorized contact name" do
    assert item_fields(:restricted_task_page_item) == %{
             due_at: {:timestamp, true, nil},
             due_kind: {{:enum, [:calendar_day, :instant]}, true, nil},
             owner_name: {:string, true, nil}
           }
  end

  test "a workflow cannot request a member's task page" do
    query = Model.module_for(Tasks, :query, :page_tasks)

    assert EhosContract.query(Tasks, struct!(query), actor: Actor.system(:workflow)) ==
             {:error, :not_declared}
  end

  defp item_fields(name) do
    value = Enum.find(Model.fetch(Crm.Domain).values, &(&1.name == name))
    Map.new(value.fields, &{&1.name, {&1.type, &1.optional, &1[:refers_to]}})
  end
end
