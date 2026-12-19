defmodule Crm.Tasks.Task do
  @moduledoc """
  What a task decides: it starts to do unless told otherwise, it moves only to a status it is not
  in, a link names one record and is made once, and only a link that was made is unmade. The
  trash is the lifecycle's.
  """

  use Crm.Contracts.Tasks, aggregate: :task

  alias Crm.Links

  @impl true
  def create_task(%CreateTask{} = command, _state) do
    if Crm.Tasks.Deadline.valid?(command) do
      emit(%Created{
        task_id: command.task_id,
        title: command.title,
        body: command.body,
        due_at: command.due_at,
        status: command.status || :todo,
        assignee_id: command.assignee_id,
        due_kind: command.due_kind
      })
    else
      reject(:valid_task_deadline)
    end
  end

  @impl true
  def edit_task(%EditTask{} = command, _state) do
    if Crm.Tasks.Deadline.valid?(command) do
      emit(%Edited{
        task_id: command.task_id,
        title: command.title,
        body: command.body,
        due_at: command.due_at,
        due_kind: command.due_kind
      })
    else
      reject(:valid_task_deadline)
    end
  end

  @impl true
  def change_task_status(%ChangeTaskStatus{expected_status_event_id: expected}, %State{
        status_event_id: current
      })
      when not is_nil(expected) and expected != current,
      do: reject(:current_task_status)

  def change_task_status(%ChangeTaskStatus{status: status}, %State{progress: status}),
    do: reject(:another_status)

  def change_task_status(%ChangeTaskStatus{status: status}, %State{
        progress: :done,
        last_open_status: prior
      })
      when status != prior and not (is_nil(prior) and status == :todo),
      do: reject(:reopen_to_prior_status)

  def change_task_status(%ChangeTaskStatus{task_id: id, status: status}, _state),
    do: emit(%StatusChanged{task_id: id, status: status})

  @impl true
  def assign_task(%AssignTask{task_id: id, assignee_id: assignee}, _state),
    do: emit(%Assigned{task_id: id, assignee_id: assignee})

  @impl true
  def link_task(%LinkTask{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do: reject(:linked_once),
          else:
            emit(%Linked{
              task_id: command.task_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            })
    end
  end

  @impl true
  def unlink_task(%UnlinkTask{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do:
            emit(%Unlinked{
              task_id: command.task_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            }),
          else: reject(:only_a_linked_record)
    end
  end

  @impl true
  def delete_task(%DeleteTask{task_id: id}, _state), do: emit(%Deleted{task_id: id})

  @impl true
  def restore_task(%RestoreTask{task_id: id}, _state), do: emit(%Restored{task_id: id})

  @impl true
  def destroy_task(%DestroyTask{task_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{task_id: id})
    else
      reject(:current_trash_period)
    end
  end

  @impl true
  def evolve(state, %Created{} = event), do: progress(state, event)
  def evolve(state, %StatusChanged{} = event), do: progress(state, event)
  def evolve(state, %Linked{} = link), do: %{state | links: Links.add(state.links, link)}
  def evolve(state, %Unlinked{} = link), do: %{state | links: Links.remove(state.links, link)}

  def evolve(state, %Deleted{__meta__: meta}),
    do: %{state | deletion_event_id: meta.id, deleted_at: meta.occurred_at}

  def evolve(state, %Restored{}), do: %{state | deletion_event_id: nil, deleted_at: nil}
  def evolve(state, _), do: state

  defp progress(state, event) do
    prior = if event.status == :done, do: state.last_open_status, else: event.status
    %{state | progress: event.status, last_open_status: prior, status_event_id: event.__meta__.id}
  end
end
