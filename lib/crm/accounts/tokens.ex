defmodule Crm.Accounts.Tokens do
  @moduledoc """
  A connected account's provider tokens, in the table `provider_tokens`, never in the log:
  sealed with AES-256-GCM under `PROVIDER_TOKEN_KEY`, the account's id as associated data, so a
  row moved to another account does not open. `access_token/1` renews an access token about to
  expire with the refresh token, through `Crm.Accounts.Providers`. Disconnecting an account
  deletes its tokens (`Crm.Accounts.ForgetTokens`). No token is ever logged.
  """

  import Ecto.Query

  alias Crm.Accounts.Providers
  alias Crm.Repo

  @doc "Keeps the tokens `tokens` (`refresh_token`, `access_token`, `expires_at`) of an account."
  @spec put(String.t(), atom(), map()) :: :ok
  def put(account_id, provider, tokens) do
    sealed =
      seal(
        account_id,
        :erlang.term_to_binary(Map.take(tokens, [:refresh_token, :access_token, :expires_at]))
      )

    Repo.insert_all(
      "provider_tokens",
      [
        %{
          connected_account_id: account_id,
          provider: Atom.to_string(provider),
          sealed: sealed,
          updated_at: DateTime.utc_now()
        }
      ],
      on_conflict: {:replace, [:sealed, :updated_at]},
      conflict_target: :connected_account_id
    )

    :ok
  end

  @doc """
  An access token for the account, renewed when it expires within a minute: `{:ok, token}`, or
  `{:error, :not_connected}` without tokens, or the provider's refusal.
  """
  @spec access_token(String.t()) :: {:ok, String.t()} | {:error, term()}
  def access_token(account_id) do
    case fetch(account_id) do
      nil ->
        {:error, :not_connected}

      {provider, tokens} ->
        if fresh?(tokens),
          do: {:ok, tokens.access_token},
          else: renew(account_id, provider, tokens)
    end
  end

  defp renew(account_id, provider, tokens) do
    with {:ok, renewed} <- Providers.refresh(provider, tokens.refresh_token) do
      # A provider may answer without a new refresh token: the old one stays good.
      renewed = Map.put_new(renewed, :refresh_token, tokens.refresh_token)
      :ok = put(account_id, provider, renewed)
      {:ok, renewed.access_token}
    end
  end

  defp fresh?(%{access_token: token, expires_at: %DateTime{} = at}) when is_binary(token),
    do: DateTime.compare(at, DateTime.add(DateTime.utc_now(), 60)) == :gt

  defp fresh?(_tokens), do: false

  @doc "Deletes the account's tokens."
  @spec delete(String.t()) :: :ok
  def delete(account_id) do
    Repo.delete_all(from(t in "provider_tokens", where: t.connected_account_id == ^account_id))
    :ok
  end

  @doc "Whether the account has tokens."
  @spec connected?(String.t()) :: boolean()
  def connected?(account_id),
    do: Repo.exists?(from(t in "provider_tokens", where: t.connected_account_id == ^account_id))

  defp fetch(account_id) do
    from(t in "provider_tokens",
      where: t.connected_account_id == ^account_id,
      select: {t.provider, t.sealed}
    )
    |> Repo.one()
    |> case do
      nil ->
        nil

      {provider, sealed} ->
        {String.to_existing_atom(provider),
         :erlang.binary_to_term(unseal(account_id, sealed), [:safe])}
    end
  end

  defp seal(account_id, plain) do
    iv = :crypto.strong_rand_bytes(12)
    {cipher, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, plain, account_id, true)
    iv <> tag <> cipher
  end

  defp unseal(account_id, <<iv::binary-12, tag::binary-16, cipher::binary>>) do
    case :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, cipher, account_id, tag, false) do
      :error -> raise "a provider token did not open under PROVIDER_TOKEN_KEY"
      plain -> plain
    end
  end

  defp key do
    :crm
    |> Application.fetch_env!(__MODULE__)
    |> Keyword.fetch!(:key)
    |> Base.decode64!()
  end
end
