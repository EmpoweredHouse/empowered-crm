defmodule Crm.Accounts.ConnectedAccountsTable do
  @moduledoc """
  The read model `connected_accounts`: one row per connected account, with its mail and calendar
  settings, Twenty's defaults until the owner changes them. A disconnected account leaves it.
  """

  use Crm.Contracts.Accounts, read_model: :connected_accounts

  alias Crm.ReadModels

  # Twenty's defaults for a channel it creates.
  @defaults %{
    mail_visibility: :share_everything,
    mail_contact_policy: :sent,
    exclude_non_professional_emails: true,
    exclude_group_emails: true,
    calendar_visibility: :share_everything,
    calendar_contact_policy: :as_participant_and_organizer,
    exclude_private_events: false
  }

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Accounts,
      read_model: :connected_accounts,
      table: "connected_accounts",
      key: :connected_account_id,
      columns: &%{owner_id: &1.owner_id}
    }

  @doc "Active identities and channel settings, excluding the personal handle."
  @spec settings([String.t()]) :: map()
  def settings(ids) do
    import Ecto.Query

    from(a in "connected_accounts",
      where: a.connected_account_id in ^ids,
      select: {a.connected_account_id, {a.owner_id, fragment("? - 'handle'::text", a.data)}}
    )
    |> ReadModels.repo().all()
    |> Map.new()
  end

  @doc "An operational row must agree with the indexed identity and owner."
  @spec operational(String.t()) :: map() | nil
  def operational(id) do
    import Ecto.Query

    query =
      from(a in "connected_accounts",
        where: a.connected_account_id == ^id,
        select: {a.owner_id, a.data}
      )

    with {owner, data} when is_map(data) <- ReadModels.repo().one(query),
         {:ok, %{connected_account_id: ^id, owner_id: ^owner} = account} <- decode(data) do
      account
    else
      _ -> nil
    end
  end

  defp decode(data) do
    model = EhosContract.Model.fetch(Crm.Contracts.Accounts)
    row = Enum.find(model.read_models, &(&1.name == :connected_accounts))
    EhosContract.Codec.decode(row.fields, data, EhosContract.Codec.values(model.domain))
  end

  @impl true
  def connected(%Connected{} = event) do
    ReadModels.put(
      table(),
      ReadModels.take(event, [:connected_account_id, :owner_id, :provider, :handle])
      |> Map.merge(@defaults)
      |> Map.put(:connected_at, ReadModels.at(event))
    )
  end

  @impl true
  def mail_settings_changed(%MailSettingsChanged{} = event) do
    ReadModels.update(table(), event.connected_account_id, fn row ->
      Map.merge(row, %{
        mail_visibility: event.visibility,
        mail_contact_policy: event.contact_policy,
        exclude_non_professional_emails: event.exclude_non_professional_emails,
        exclude_group_emails: event.exclude_group_emails
      })
    end)
  end

  @impl true
  def calendar_settings_changed(%CalendarSettingsChanged{} = event) do
    ReadModels.update(table(), event.connected_account_id, fn row ->
      Map.merge(row, %{
        calendar_visibility: event.visibility,
        calendar_contact_policy: event.contact_policy,
        exclude_private_events: event.exclude_private_events
      })
    end)
  end

  @impl true
  def disconnected(%Disconnected{connected_account_id: id}), do: ReadModels.delete(table(), id)

  @impl true
  def forget(:workspace_member, id) do
    import Ecto.Query

    for account <-
          ReadModels.repo().all(
            from(r in "connected_accounts",
              where: r.owner_id == ^id,
              select: r.connected_account_id
            )
          ) do
      ReadModels.update(table(), account, &%{&1 | handle: nil})
    end

    :ok
  end

  @impl true
  def reset, do: ReadModels.reset(table())
end
