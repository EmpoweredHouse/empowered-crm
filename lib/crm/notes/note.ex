defmodule Crm.Notes.Note do
  @moduledoc """
  What a note decides: a link names one record and is made once, and only a link that was made is
  unmade. The trash is the lifecycle's.
  """

  use Crm.Contracts.Notes, aggregate: :note

  alias Crm.Links

  @impl true
  def create_note(%CreateNote{note_id: id, title: title, body: body}, _state),
    do: emit(%Created{note_id: id, title: title, body: body})

  @impl true
  def edit_note(%EditNote{note_id: id, title: title, body: body}, _state),
    do: emit(%Edited{note_id: id, title: title, body: body})

  @impl true
  def link_note(%LinkNote{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do: reject(:linked_once),
          else:
            emit(%Linked{
              note_id: command.note_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            })
    end
  end

  @impl true
  def unlink_note(%UnlinkNote{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do:
            emit(%Unlinked{
              note_id: command.note_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            }),
          else: reject(:only_a_linked_record)
    end
  end

  @impl true
  def delete_note(%DeleteNote{note_id: id}, _state), do: emit(%Deleted{note_id: id})

  @impl true
  def restore_note(%RestoreNote{note_id: id}, _state), do: emit(%Restored{note_id: id})

  @impl true
  def destroy_note(%DestroyNote{note_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{note_id: id})
    else
      reject(:current_trash_period)
    end
  end

  @impl true
  def evolve(state, %Linked{} = link), do: %{state | links: Links.add(state.links, link)}
  def evolve(state, %Unlinked{} = link), do: %{state | links: Links.remove(state.links, link)}

  def evolve(state, %Deleted{__meta__: meta}),
    do: %{state | deletion_event_id: meta.id, deleted_at: meta.occurred_at}

  def evolve(state, %Restored{}), do: %{state | deletion_event_id: nil, deleted_at: nil}
  def evolve(state, _), do: state
end
