defmodule Crm.Accounts.ConnectedAccount do
  @moduledoc """
  What a connected account decides: it belongs to the member the host says connected it
  (`Crm.Supplier`), whose handle is their personal data. Who may change it afterwards, and
  whether it is still connected, dispatch holds before the decision (`actor_is`, the lifecycle).
  """

  use Crm.Contracts.Accounts, aggregate: :connected_account

  @impl true
  def connect_account(%ConnectAccount{provider: :imap_smtp_caldav}, _state),
    do: reject(:supported_provider)

  def connect_account(%ConnectAccount{} = command, _state) do
    emit(%Connected{
      connected_account_id: command.connected_account_id,
      owner_id: command.owner_id,
      provider: command.provider,
      handle: command.handle
    })
  end

  @impl true
  def configure_mail(%ConfigureMail{} = command, _state) do
    emit(%MailSettingsChanged{
      connected_account_id: command.connected_account_id,
      visibility: command.visibility,
      contact_policy: command.contact_policy,
      exclude_non_professional_emails: command.exclude_non_professional_emails,
      exclude_group_emails: command.exclude_group_emails
    })
  end

  @impl true
  def configure_calendar(%ConfigureCalendar{} = command, _state) do
    emit(%CalendarSettingsChanged{
      connected_account_id: command.connected_account_id,
      visibility: command.visibility,
      contact_policy: command.contact_policy,
      exclude_private_events: command.exclude_private_events
    })
  end

  @impl true
  def disconnect_account(%DisconnectAccount{connected_account_id: id}, _state),
    do: emit(%Disconnected{connected_account_id: id})

  @impl true
  def evolve(state, %Connected{owner_id: owner}), do: %{state | owner_id: owner}
  def evolve(state, _changes_no_owner), do: state
end
