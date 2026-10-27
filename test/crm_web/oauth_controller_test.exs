defmodule CrmWeb.OAuthControllerTest do
  use CrmWeb.LiveCase
  use Oban.Testing, repo: Crm.Repo

  alias Crm.Accounts.Tokens

  defp start(conn) do
    conn = conn |> signed_in() |> get(~p"/settings/accounts/connect/google")
    location = redirected_to(conn, 302)
    assert location =~ "https://accounts.google.com/o/oauth2/v2/auth?"
    %{"state" => state} = location |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    {conn, state}
  end

  defp provider_stub do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.host do
        "oauth2.googleapis.com" ->
          Req.Test.json(conn, %{
            "access_token" => "access",
            "refresh_token" => "refresh",
            "expires_in" => 3600
          })

        "www.googleapis.com" ->
          Req.Test.json(conn, %{"email" => "Tim@Apple.dev"})
      end
    end)
  end

  test "a member connects a Google account: its tokens are sealed and its imports queued", %{
    conn: conn
  } do
    provider_stub()
    {conn, state} = start(conn)

    conn =
      conn
      |> recycle_session()
      |> get(~p"/settings/accounts/callback/google?code=c1&state=#{state}")

    assert redirected_to(conn) == "/settings/accounts"

    actor = EhOsContract.Actor.credential("member-tim", member_capabilities())

    assert [%{connected_account_id: id, handle: "tim@apple.dev", provider: :google}] =
             CrmWeb.ContractCall.rows(actor, "crm.connected_accounts_of_member", %{
               owner_id: "member-tim"
             })

    assert Tokens.connected?(id)
    assert_enqueued(worker: Crm.Import.Job, args: %{connected_account_id: id, kind: "mail"})
    assert_enqueued(worker: Crm.Import.Job, args: %{connected_account_id: id, kind: "calendar"})

    # Connecting the same address again keeps the account, with the new tokens.
    {conn, state} = start(build_conn())

    conn
    |> recycle_session()
    |> get(~p"/settings/accounts/callback/google?code=c2&state=#{state}")

    assert [_one] =
             CrmWeb.ContractCall.rows(actor, "crm.connected_accounts_of_member", %{
               owner_id: "member-tim"
             })
  end

  test "a callback with a state the CRM did not send is refused", %{conn: conn} do
    provider_stub()
    {conn, _state} = start(conn)

    conn =
      conn
      |> recycle_session()
      |> get(~p"/settings/accounts/callback/google?code=c1&state=forged")

    assert response(conn, 400) =~ "could not be verified"
  end

  test "the settings page lists the member's accounts and blocks a domain", %{conn: conn} do
    actor = EhOsContract.Actor.credential("member-tim", member_capabilities())

    {:ok, _} =
      CrmWeb.ContractCall.command(actor, "crm.connect_account", %{
        provider: :google,
        handle: "tim@apple.dev"
      })

    {:ok, view, _html} = live(signed_in(conn), ~p"/settings/accounts")
    assert render(view) =~ "tim@apple.dev"
    assert has_element?(view, "#connect-google")

    view |> form("#block-form", block: %{handle: "@spam.example"}) |> render_submit()
    assert view |> element("#blocked") |> render() =~ "@spam.example"
  end

  # The session the redirect wrote, carried to the next request as a browser would.
  defp recycle_session(conn) do
    session = conn.private.plug_session

    build_conn()
    |> Plug.Test.init_test_session(session)
  end
end
