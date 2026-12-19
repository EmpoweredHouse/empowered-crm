defmodule Crm.Opportunities.Coverage do
  @moduledoc """
  Follow-up coverage for one authorized shared opportunity review.

  The caller supplies the current view and resolution from the same snapshot,
  a Warsaw deadline window at resolution time, and complete authorized facts.
  Opportunities are keyed by ID with an explicit open decision. Task access is
  the assignee's confirmed state, separate from authority to use the facts.
  Only review metadata, deal identities, counts and warnings leave the calculation.
  """
  alias Crm.OpportunityViews.Definition
  alias Crm.Tasks.Deadline

  @spec calculate(map()) :: {:ok, map()} | {:error, :unavailable}
  def calculate(%{
        current: %{
          shared: true,
          opportunity_view_id: id,
          revision: revision,
          definition: definition
        },
        resolution: %{
          opportunity_view_id: id,
          revision: revision,
          definition: definition,
          opportunity_ids: ids,
          resolved_at: %DateTime{} = at
        },
        window: %{now: at, today: %Date{}, tomorrow: %DateTime{}, later: %DateTime{}} = window,
        opportunities: {:authorized, :complete, deals},
        tasks: {:authorized, :complete, tasks}
      })
      when is_binary(id) and id != "" and is_integer(revision) and revision > 0 and is_list(ids) and
             is_map(deals) and is_list(tasks) do
    with %{} = filters <- Definition.parse(definition),
         true <- Enum.all?(ids, &(identity?(&1) and complete?(deals[&1]))),
         true <- Enum.all?(tasks, &known?/1) do
      included =
        ids |> Enum.uniq() |> Enum.filter(&(deals[&1].open? and is_nil(deals[&1].deleted_at)))

      review = %{
        opportunity_view_id: id,
        revision: revision,
        filters: filters,
        resolved_at: at,
        opportunity_ids: included,
        total: length(included),
        covered: 0,
        overdue: 0,
        attention: %{}
      }

      flags = task_flags(tasks, window)
      {:ok, Enum.reduce(included, review, &count(&1, deals[&1], Map.get(flags, &1, []), &2))}
    else
      _ -> {:error, :unavailable}
    end
  end

  def calculate(_), do: {:error, :unavailable}

  defp identity?(id), do: is_binary(id) and String.trim(id) != ""

  defp complete?(%{open?: open, deleted_at: deleted, owner_id: owner}),
    do:
      is_boolean(open) and (is_nil(deleted) or match?(%DateTime{}, deleted)) and
        (is_nil(owner) or identity?(owner))

  defp complete?(_), do: false

  defp known?(%{kind: :meeting}), do: true
  defp known?(%{kind: :task, deleted_at: %DateTime{}}), do: true
  defp known?(%{kind: :task, status: :done}), do: true

  defp known?(
         %{
           kind: :task,
           deleted_at: nil,
           status: status,
           opportunity_ids: ids,
           access: access,
           assignee_id: assignee,
           due_at: due,
           due_kind: kind
         } = task
       ) do
    status in [:todo, :in_progress] and access in [:allowed, :blocked] and
      is_list(ids) and Enum.all?(ids, &identity?/1) and (is_nil(assignee) or identity?(assignee)) and
      (is_nil(due) or match?(%DateTime{}, due)) and kind in [nil, :instant, :calendar_day] and
      Deadline.valid?(task)
  end

  defp known?(_), do: false

  defp task_flags(tasks, window) do
    for %{kind: :task, deleted_at: nil, status: status} = task <- tasks,
        status != :done,
        group = Deadline.classify(task, window),
        id <- task.opportunity_ids,
        reduce: %{} do
      acc ->
        flags =
          Map.get(acc, id, [])
          |> flag(:qualifies, group != :undated and not is_nil(task.assignee_id))
          |> flag(:overdue, group == :overdue)
          |> flag(:access_blocked, task.access == :blocked)

        Map.put(acc, id, flags)
    end
  end

  defp flag(flags, key, true), do: Enum.uniq([key | flags])
  defp flag(flags, _, false), do: flags

  defp count(id, deal, flags, review) do
    owned = not is_nil(deal.owner_id)
    qualifies = :qualifies in flags
    overdue = :overdue in flags

    warnings =
      []
      |> flag(:access_blocked, :access_blocked in flags)
      |> flag(:overdue, overdue)
      |> flag(:missing_follow_up, not qualifies)
      |> flag(:missing_owner, not owned)

    attention =
      if warnings == [], do: review.attention, else: Map.put(review.attention, id, warnings)

    %{
      review
      | attention: attention,
        covered: review.covered + if(owned and qualifies, do: 1, else: 0),
        overdue: review.overdue + if(overdue, do: 1, else: 0)
    }
  end
end
