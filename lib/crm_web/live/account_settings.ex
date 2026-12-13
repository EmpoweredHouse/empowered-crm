defmodule CrmWeb.Live.AccountSettings do
  @moduledoc """
  Reads the member's two independent settings sections. Only accounts returned by the
  contract are enriched with local sync status and credential presence.
  """

  alias Crm.Accounts.Tokens
  alias Crm.Import.Sync
  alias CrmWeb.{ContractCall, RecordQuery}

  @type section :: [map()] | :denied | :unavailable

  @spec read(ContractCall.as()) ::
          {:ok, %{actor: EhosContract.Actor.t(), accounts: section(), blocklist: section()}}
          | {:error, term()}
  def read(as) do
    with {:ok, actor} <- ContractCall.actor(as),
         {:ok, accounts} <- section(actor, "crm.connected_accounts_of_member", &enrich/1),
         {:ok, blocklist} <- section(actor, "crm.blocklist_of_member") do
      {:ok, %{actor: actor, accounts: accounts, blocklist: blocklist}}
    end
  end

  # A cancelled query can raise instead of returning an engine refusal. Keep the
  # operational reads inside the same boundary, without swallowing schema errors.
  @transient [
    :query_canceled,
    :lock_not_available,
    :deadlock_detected,
    :serialization_failure,
    :admin_shutdown,
    :crash_shutdown,
    :cannot_connect_now,
    :too_many_connections,
    :idle_session_timeout
  ]

  defp section(actor, name, prepare \\ &Function.identity/1) do
    if ContractCall.can?(actor, name) do
      result(RecordQuery.current().read(actor, name, %{owner_id: actor.subject}), prepare)
    else
      {:ok, :denied}
    end
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      if transient?(error), do: {:ok, :unavailable}, else: reraise(error, __STACKTRACE__)
  end

  defp transient?(%DBConnection.ConnectionError{}), do: true
  defp transient?(%Postgrex.Error{postgres: %{pg_code: "08" <> _}}), do: true
  defp transient?(%Postgrex.Error{postgres: %{code: code}}), do: code in @transient
  defp transient?(_error), do: false

  defp result({:ok, rows}, prepare) when is_list(rows), do: {:ok, prepare.(rows)}
  defp result({:error, reason} = error, _) when reason in [:expired, :signed_out], do: error

  defp result({:error, reason}, _)
       when reason in [:missing_capability, :unscoped_grant, :outside_scope, :not_found],
       do: {:ok, :denied}

  defp result({:error, _}, _), do: {:ok, :unavailable}

  defp enrich(accounts) do
    for account <- accounts do
      %{
        account: account,
        status: Sync.status(account.connected_account_id),
        authorized: Tokens.connected?(account.connected_account_id)
      }
    end
  end
end
