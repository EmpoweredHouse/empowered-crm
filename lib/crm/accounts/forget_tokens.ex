defmodule Crm.Accounts.ForgetTokens do
  @moduledoc """
  Deletes a disconnected account's provider tokens and where its imports had got to, in the
  transaction that disconnects it: nothing can call the provider as the account afterwards.
  """

  use Crm.Contracts.Accounts, effect: :forget_tokens

  import Ecto.Query

  @impl true
  def disconnected(%Disconnected{connected_account_id: id}) do
    :ok = Crm.Accounts.Tokens.delete(id)
    Crm.Repo.delete_all(from(s in "import_syncs", where: s.connected_account_id == ^id))
    :ok
  end
end
