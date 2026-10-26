defmodule Crm.Calendar.CalendarEvent do
  @moduledoc """
  What a meeting decides: a link names one record and is made once, and only a link that was made
  is unmade. Its creation, changes and cancellation are recorded by the import, and decide nothing
  here.
  """

  use Crm.Contracts.Calendar, aggregate: :calendar_event

  alias Crm.Links

  @impl true
  def link_meeting(%LinkMeeting{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do: reject(:linked_once),
          else:
            emit(%Linked{
              calendar_event_id: command.calendar_event_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            })
    end
  end

  @impl true
  def unlink_meeting(%UnlinkMeeting{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do:
            emit(%Unlinked{
              calendar_event_id: command.calendar_event_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            }),
          else: reject(:only_a_linked_record)
    end
  end

  @impl true
  def evolve(state, %Linked{} = link), do: %{state | links: Links.add(state.links, link)}
  def evolve(state, %Unlinked{} = link), do: %{state | links: Links.remove(state.links, link)}
  def evolve(state, _imported_changed_or_canceled), do: state
end
