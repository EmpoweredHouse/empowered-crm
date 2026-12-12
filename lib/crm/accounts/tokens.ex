defmodule Crm.Accounts.Tokens do
  @moduledoc """
  A connected account's provider tokens, in the table `provider_tokens`, never in the log:
  sealed with AES-256-GCM under `PROVIDER_TOKEN_KEY`, the account's id as associated data, so a
  row moved to another account does not open. `access_token/1` renews an access token about to
  expire with the refresh token, through `Crm.Accounts.Providers`. Disconnecting an account
  deletes its tokens (`Crm.Accounts.ForgetTokens`). No token is ever logged.
  """

  import Ecto.Query

  alias Crm.Accounts.{Active, Providers}
  alias Crm.Repo

  @doc "Installs credentials for an active account after OAuth completion."
  @spec put(String.t(), atom(), map()) :: :ok | {:error, :not_connected}
  def put(id, provider, tokens) do
    result =
      Active.locked(fn ->
        with {:ok, %{provider: ^provider}} <- Active.fetch(id) do
          Repo.insert_all(
            "provider_tokens",
            [
              %{
                connected_account_id: id,
                provider: Atom.to_string(provider),
                sealed: sealed(id, tokens),
                updated_at: DateTime.utc_now()
              }
            ],
            on_conflict: {:replace, [:sealed, :provider, :updated_at]},
            conflict_target: :connected_account_id
          )

          {:ok, :installed}
        else
          _ -> {:error, :not_connected}
        end
      end)

    case result do
      {:ok, :installed} -> :ok
      error -> error
    end
  end

  defp sealed(id, tokens),
    do:
      seal(
        id,
        :erlang.term_to_binary(Map.take(tokens, [:refresh_token, :access_token, :expires_at]))
      )

  @doc "An opaque identity for the exact sealed credentials used by a run."
  @spec generation(String.t(), atom()) :: binary() | nil
  def generation(id, provider) do
    if sealed = Repo.one(from(t in query(id, provider), select: t.sealed)),
      do: :crypto.hash(:sha256, sealed)
  end

  defp query(id, provider),
    do:
      from(t in "provider_tokens",
        where: t.connected_account_id == ^id and t.provider == ^Atom.to_string(provider)
      )

  @doc "Returns a current token, refreshing only the exact credentials that expired."
  @spec access_token(String.t()) :: {:ok, String.t()} | {:error, term()}
  def access_token(id) do
    with {:ok, account} <- Active.fetch(id),
         {:ok, token, _generation} <- access_token(id, generation(id, account.provider)) do
      {:ok, token}
    end
  end

  @spec access_token(String.t(), binary() | nil) :: {:ok, String.t(), binary()} | {:error, term()}
  def access_token(id, generation) do
    with {:ok, {provider, sealed}} <- Active.locked(fn -> current(id, generation) end) do
      tokens = :erlang.binary_to_term(unseal(id, sealed), [:safe])

      if fresh?(tokens),
        do: {:ok, tokens.access_token, generation},
        else: renew(id, provider, tokens, sealed)
    end
  end

  defp current(id, generation) do
    with {:ok, %{provider: provider}} <- Active.fetch(id),
         sealed when is_binary(sealed) <-
           Repo.one(from(t in query(id, provider), select: t.sealed)),
         ^generation <- :crypto.hash(:sha256, sealed) do
      {:ok, {provider, sealed}}
    else
      _ -> {:error, :not_connected}
    end
  end

  defp renew(id, provider, %{refresh_token: token} = tokens, previous)
       when is_binary(token) and token != "" do
    with {:ok, renewed} <- Providers.refresh(provider, tokens.refresh_token),
         replacement = sealed(id, Map.put_new(renewed, :refresh_token, tokens.refresh_token)),
         {:ok, :rotated} <- Active.locked(fn -> rotate(id, provider, previous, replacement) end) do
      {:ok, renewed.access_token, :crypto.hash(:sha256, replacement)}
    end
  end

  defp renew(_, _, _, _), do: {:error, :missing_refresh_token}

  defp rotate(id, provider, previous, replacement) do
    with {:ok, %{provider: ^provider}} <- Active.fetch(id),
         {1, _} <-
           Repo.update_all(from(t in query(id, provider), where: t.sealed == ^previous),
             set: [sealed: replacement, updated_at: DateTime.utc_now()]
           ) do
      {:ok, :rotated}
    else
      _ -> {:error, :not_connected}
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
