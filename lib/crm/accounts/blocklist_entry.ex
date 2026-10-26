defmodule Crm.Accounts.BlocklistEntry do
  @moduledoc """
  What a blocklist entry decides: a member blocks a handle once, which the host supplies as
  `already_blocked` (`Crm.Supplier`). Who unblocks it, and that it is unblocked once, dispatch
  holds before the decision.
  """

  use Crm.Contracts.Accounts, aggregate: :blocklist_entry

  @impl true
  def block_handle(%BlockHandle{already_blocked: true}, _state), do: reject(:blocked_once)

  def block_handle(%BlockHandle{} = command, _state),
    do:
      emit(%HandleBlocked{
        blocklist_entry_id: command.blocklist_entry_id,
        owner_id: command.owner_id,
        handle: command.handle
      })

  @impl true
  def unblock_handle(%UnblockHandle{blocklist_entry_id: id}, _state),
    do: emit(%HandleUnblocked{blocklist_entry_id: id})

  @impl true
  def evolve(state, %HandleBlocked{owner_id: owner}), do: %{state | owner_id: owner}
  def evolve(state, _changes_no_owner), do: state
end
