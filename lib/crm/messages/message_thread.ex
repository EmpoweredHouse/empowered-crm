defmodule Crm.Messages.MessageThread do
  @moduledoc """
  What a thread decides: a link names one record and is made once, and only a link that was made
  is unmade. The emails of a thread are recorded by the import, and decide nothing here.
  """

  use Crm.Contracts.Messages, aggregate: :message_thread

  alias Crm.Links

  @impl true
  def link_thread(%LinkThread{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do: reject(:linked_once),
          else:
            emit(%Linked{
              message_thread_id: command.message_thread_id,
              company_id: command.company_id,
              person_id: command.person_id,
              opportunity_id: command.opportunity_id
            })
    end
  end

  @impl true
  def unlink_thread(%UnlinkThread{} = command, %State{links: links}) do
    case Links.key(command) do
      :error ->
        reject(:one_record)

      {:ok, key} ->
        if key in links,
          do:
            emit(%Unlinked{
              message_thread_id: command.message_thread_id,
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
end
