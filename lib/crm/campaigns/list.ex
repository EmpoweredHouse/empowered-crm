defmodule Crm.Campaigns.List do
  @moduledoc "What a list decides: a person is on it once, and taken off only when on it."

  use Crm.Contracts.Campaigns, aggregate: :list

  @impl true
  def create_list(%CreateList{list_id: id, name: name}, _state),
    do: emit(%Created{list_id: id, name: name})

  @impl true
  def rename_list(%RenameList{list_id: id, name: name}, _state),
    do: emit(%Renamed{list_id: id, name: name})

  @impl true
  def add_to_list(%AddToList{list_id: id, person_id: person}, %State{members: members}) do
    if person in members,
      do: reject(:member_once),
      else: emit(%MemberAdded{list_id: id, person_id: person})
  end

  @impl true
  def remove_from_list(%RemoveFromList{list_id: id, person_id: person}, %State{members: members}) do
    if person in members,
      do: emit(%MemberRemoved{list_id: id, person_id: person}),
      else: reject(:only_a_member)
  end

  @impl true
  def evolve(state, %MemberAdded{person_id: person}),
    do: %{state | members: [person | state.members]}

  def evolve(state, %MemberRemoved{person_id: person}),
    do: %{state | members: state.members -- [person]}

  def evolve(state, _named), do: state
end
