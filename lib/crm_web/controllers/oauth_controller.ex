defmodule CrmWeb.OAuthController do
  @moduledoc """
  Connecting a member's Google or Microsoft account, behind `:signed_in`: `connect` sends the
  browser to the provider with a state and a PKCE challenge kept in the session, and `callback`
  takes it back, refuses a state that is not the one it sent, exchanges the code for tokens and
  connects the account as the member (`crm.connect_account`, through `CrmWeb.ContractCall`), its
  tokens sealed in the same transaction (`Crm.Accounts.Tokens`). An account the member already
  connected at that address keeps its id and takes the new tokens. Nothing of a token is logged
  or put in a page.
  """

  use CrmWeb, :controller

  require Logger

  alias Crm.Accounts.Providers
  alias CrmWeb.AccountConnection

  @session "crm_oauth"

  @doc "Sends the browser to sign in at the provider."
  def connect(conn, %{"provider" => provider}) do
    with {:ok, provider} <- provider(provider),
         true <- Providers.configured?(provider),
         {:ok, pending} <- AccountConnection.begin_oauth(get_session(conn), provider) do
      state = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
      verifier = Providers.verifier()

      conn
      |> put_session(
        @session,
        Map.merge(pending, %{
          "state" => state,
          "verifier" => verifier,
          "provider" => Atom.to_string(provider)
        })
      )
      |> redirect(
        external: Providers.authorize_url(provider, state, verifier, redirect_uri(provider))
      )
    else
      _not ->
        conn
        |> put_flash(:error, "This provider cannot be connected here yet.")
        |> redirect(to: ~p"/settings/accounts")
    end
  end

  @doc "Takes the browser back from the provider, and connects the account."
  def callback(conn, %{"provider" => provider} = params) do
    pending = get_session(conn, @session) || %{}
    conn = delete_session(conn, @session)

    with {:ok, provider} <- provider(provider),
         true <- pending["provider"] == Atom.to_string(provider),
         state when is_binary(state) <- params["state"],
         true <-
           is_binary(pending["state"]) and Plug.Crypto.secure_compare(state, pending["state"]),
         code when is_binary(code) <- params["code"] do
      finish(conn, provider, code, pending)
    else
      _forged ->
        conn |> put_status(400) |> text("The sign-in at the provider could not be verified.")
    end
  end

  defp finish(conn, provider, code, pending) do
    case AccountConnection.complete(
           get_session(conn),
           provider,
           code,
           pending,
           redirect_uri(provider)
         ) do
      {:ok, :queued} ->
        conn
        |> put_flash(:info, "Account connected. Its email and meetings are on their way.")
        |> redirect(to: ~p"/settings/accounts")

      {:error, reason} ->
        Logger.warning("connecting an account failed: #{Crm.Import.Sync.kind_of(reason)}")

        conn
        |> put_flash(
          :error,
          if(is_binary(reason), do: reason, else: "The account could not be connected.")
        )
        |> redirect(to: ~p"/settings/accounts")
    end
  end

  defp provider("google"), do: {:ok, :google}
  defp provider("microsoft"), do: {:ok, :microsoft}
  defp provider(_other), do: :error

  defp redirect_uri(provider), do: url(~p"/settings/accounts/callback/#{provider}")
end
