defmodule CrmWeb.DevSignInController do
  @moduledoc """
  Signing in on a developer's machine, where there is no EHOS to sign in with. In development
  alone, the router serves it at `/auth/ehos/sign-in` and `/auth/ehos/sign-out`, in place of
  `EhOsContract.Auth.SignIn.Router`, so the sign-in link, the `:signed_in` pipeline's redirect and
  `CrmWeb.Live.SignedIn`'s lead here unchanged.

  A sign-in is `EhOsContract.Auth.Testing.sign_in/3`'s: a session row whose credential a key of
  this VM's own signed, which `EhOsContract.Auth.Session` reads as it reads one EHOS issued. The
  person is always `dev-member`, granted every capability the contracts give a person, so a page
  still calls the engine, which still decides each command against the credential.

  It works only where `config :eh_os_contract_auth, pin_keys: true` is set, which
  `config/dev.exs` alone does: `Testing.sign_in/3` raises anywhere else. The credential lives ten
  minutes and cannot be renewed, since renewing is EHOS's: then a page answers 503, or a LiveView
  is sent here, and signing in again gives a fresh one. A restart of the server forgets the key,
  and with it every session signed in before.
  """
  use CrmWeb, :controller

  alias EhOsContract.Auth.{Session, Testing}

  @subject "dev-member"
  @home "/companies"

  @doc "Signs the browser in as `dev-member`, and sends it back to `return_to`."
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def create(conn, params) do
    sign_out(conn)
    token = Testing.sign_in(@subject, capabilities())

    conn
    |> configure_session(renew: true)
    |> put_session(Session.session_key(), token)
    |> redirect(to: return_to(params))
  end

  @doc "Ends the browser's session, and sends it to the application's root, as EHOS does."
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def delete(conn, _params) do
    sign_out(conn)

    conn
    |> configure_session(drop: true)
    |> redirect(to: ~p"/")
  end

  defp sign_out(conn) do
    if token = get_session(conn, Session.session_key()), do: Testing.sign_out(token)
  end

  # Every capability a person can be granted: an event the application subscribes to is its own.
  defp capabilities do
    for contract <- EhOsContract.Registry.contracts(),
        {name, %{kind: kind}} <- EhOsContract.Model.capabilities(contract),
        kind != :subscribe,
        uniq: true,
        do: name
  end

  # A path of this application's own, never another host's (`//host`).
  defp return_to(%{"return_to" => "/" <> _ = path}) do
    if String.starts_with?(path, ["//", "/\\"]), do: @home, else: path
  end

  defp return_to(_params), do: @home
end
