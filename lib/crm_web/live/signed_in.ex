defmodule CrmWeb.Live.SignedIn do
  @moduledoc """
  The `on_mount` of the CRM's pages: the person signed in through EHOS, read from the browser's
  session as `EhOsContract.Auth.Session.actor/1` gives them, assigned as `:actor`, beside the
  session map `:session` that `CrmWeb.ContractCall` reads them from again on every call. A
  person whose sign-in has ended is sent to sign in, as the `:signed_in` pipeline sends them.

  `:session` holds the browser's own token for its session row, never EHOS's tokens.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [redirect: 2]

  alias EhOsContract.Auth.Session

  @doc false
  def on_mount(:default, _params, session, socket) do
    case Session.actor(session) do
      {:ok, actor} ->
        {:cont,
         socket
         |> assign(:actor, actor)
         |> assign(:session, Map.take(session, [Session.session_key()]))}

      {:error, _reason} ->
        {:halt, redirect(socket, to: "/auth/ehos/sign-in")}
    end
  end
end
