defmodule CrmWeb.OAuthControllerTest do
  use CrmWeb.LiveCase
  use Oban.Testing, repo: Crm.Repo

  alias Crm.Accounts.Tokens

  @selection %{"target" => "new", "mail" => "subject", "calendar" => "metadata"}

  defp start(conn, params \\ @selection) do
    conn =
      conn
      |> signed_in()
      |> post(~p"/settings/accounts/connect", Map.put(params, "provider", "google"))

    location = redirected_to(conn, 302)
    assert location =~ "https://accounts.google.com/o/oauth2/v2/auth?"
    %{"state" => state} = location |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    {conn, state}
  end

  defp provider_stub, do: Crm.ProviderFixture.stub("Tim@Apple.dev", "google-subject")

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

    actor = EhosContract.Actor.credential("member-tim", member_capabilities())

    assert [
             %{
               connected_account_id: id,
               handle: "tim@apple.dev",
               provider: :google,
               mail_visibility: :subject,
               calendar_visibility: :metadata
             }
           ] =
             CrmWeb.ContractCall.rows(actor, "crm.connected_accounts_of_member", %{
               owner_id: "member-tim"
             })

    assert Tokens.connected?(id)
    {:ok, settings, _} = live(recycle_session(conn), ~p"/settings/accounts")
    assert has_element?(settings, "#settings-accounts")
    assert has_element?(settings, "#sync-#{id}")

    assert has_element?(
             settings,
             "#reauthorize-#{id}[method=post][action='/settings/accounts/connect']"
           )

    refute has_element?(settings, "#authorize-#{id}")
    assert_enqueued(worker: Crm.Import.Job, args: %{connected_account_id: id, kind: "mail"})
    assert_enqueued(worker: Crm.Import.Job, args: %{connected_account_id: id, kind: "calendar"})

    # Connecting the same address again keeps the account, with the new tokens.
    {conn, state} = start(build_conn(), %{"reauthorize" => id})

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
    actor = EhosContract.Actor.credential("member-tim", member_capabilities())

    {:ok, _} =
      CrmWeb.ContractCall.command(actor, "crm.connect_account", %{
        provider: :google,
        handle: "tim@apple.dev"
      })

    {:ok, view, _html} = live(signed_in(conn), ~p"/settings/accounts")
    assert render(view) =~ "tim@apple.dev"
    assert has_element?(view, "#connect-google")
    assert has_element?(view, "#connect select[name=mail][required] option[value='']")
    assert has_element?(view, "#connect select[name=calendar][required] option[value='']")
    refute has_element?(view, "#connect option[selected]:not([value=''])")
    assert has_element?(view, "#connect-microsoft")
    assert has_element?(view, "form[id^=authorize-] select[name=mail]")
    refute has_element?(view, "[name=reauthorize]")

    view |> form("#block-form", block: %{handle: "@spam.example"}) |> render_submit()
    assert view |> element("#blocked") |> render() =~ "@spam.example"
  end

  test "an account opened and closed during OAuth cannot be replaced by the pending callback", %{
    conn: conn
  } do
    {conn, state} = start(conn)
    provider_stub()
    actor = EhosContract.Actor.credential("member-tim", member_capabilities())

    {:ok, receipt} =
      CrmWeb.ContractCall.command(actor, "crm.connect_account", %{
        provider: :google,
        handle: "tim@apple.dev"
      })

    id = receipt.identity.connected_account_id

    {:ok, _} =
      CrmWeb.ContractCall.command(actor, "crm.disconnect_account", %{connected_account_id: id})

    conn
    |> recycle_session()
    |> get(~p"/settings/accounts/callback/google?code=c1&state=#{state}")

    assert {:ok, []} =
             CrmWeb.ContractCall.query(actor, "crm.connected_accounts_of_member", %{
               owner_id: actor.subject
             })

    refute Tokens.connected?(id)
    refute_enqueued(worker: Crm.Import.Job)
  end

  test "a stale sign-in cannot install credentials after disconnect during address lookup", %{
    conn: conn
  } do
    id =
      given(
        "crm.connect_account",
        %{provider: :google, handle: "tim@apple.dev"},
        :connected_account_id
      )

    {conn, state} = start(conn, %{@selection | "target" => id})

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.host do
        "oauth2.googleapis.com" ->
          Req.Test.json(conn, %{"access_token" => "fixture", "refresh_token" => "fixture"})

        "www.googleapis.com" ->
          given("crm.disconnect_account", %{connected_account_id: id})

          Req.Test.json(conn, %{
            "email" => "tim@apple.dev",
            "sub" => "google-subject",
            "email_verified" => true
          })
      end
    end)

    completed =
      conn
      |> recycle_session()
      |> get(~p"/settings/accounts/callback/google?code=c1&state=#{state}")

    assert Phoenix.Flash.get(completed.assigns.flash, :error)
    refute Tokens.connected?(id)

    assert {:ok, []} =
             CrmWeb.ContractCall.query(completed, "crm.connected_accounts_of_member", %{
               owner_id: "member-tim"
             })

    refute_enqueued(worker: Crm.Import.Job)
  end

  test "a different member, expired state or revoked grant stops exchange before any provider request",
       %{conn: conn} do
    {conn, state} = start(conn)
    pending = get_session(conn, "crm_oauth")
    Req.Test.stub(Crm.Accounts.Providers, fn _ -> flunk("unexpected OAuth exchange") end)

    for {subject, grants, pending} <- [
          {"member-ana", member_capabilities(), pending},
          {"member-tim", without(["crm.connect_account"]), pending},
          {"member-tim", without(["crm.configure_mail"]), pending},
          {"member-tim", without(["crm.configure_calendar"]), pending},
          {"member-tim", without(["crm.connected_accounts_of_member"]), pending},
          {"member-tim", member_capabilities(), Map.put(pending, "issued_at", 0)}
        ] do
      completed =
        build_conn()
        |> signed_in(subject, grants)
        |> put_session("crm_oauth", pending)
        |> get(~p"/settings/accounts/callback/google?code=c1&state=#{state}")

      assert Phoenix.Flash.get(completed.assigns.flash, :error)
    end

    refute_enqueued(worker: Crm.Import.Job)
  end

  test "a successful reauthorization preserves settings and invalidates a replayed browser session",
       %{conn: conn} do
    id =
      given(
        "crm.connect_account",
        %{provider: :google, handle: "tim@apple.dev"},
        :connected_account_id
      )

    given("crm.configure_calendar", %{
      connected_account_id: id,
      visibility: :metadata,
      contact_policy: :none,
      exclude_private_events: true
    })

    provider_stub()
    {first, challenge} = start(build_conn(), %{@selection | "target" => id})

    first
    |> recycle_session()
    |> get(~p"/settings/accounts/callback/google?code=initial&state=#{challenge}")

    initial = Tokens.generation(id, :google)
    assert is_binary(initial)
    {conn, state} = start(conn, %{"reauthorize" => id})
    provider_stub()
    callback = ~p"/settings/accounts/callback/google?code=c1&state=#{state}"
    completed = conn |> recycle_session() |> get(callback)

    assert {:ok, [%{connected_account_id: ^id, calendar_visibility: :metadata}]} =
             CrmWeb.ContractCall.query(completed, "crm.connected_accounts_of_member", %{
               owner_id: "member-tim"
             })

    generation = Tokens.generation(id, :google)
    assert is_binary(generation) and generation != initial
    Req.Test.stub(Crm.Accounts.Providers, fn _ -> flunk("replayed OAuth exchange") end)
    conn |> recycle_session() |> get(callback)
    assert Tokens.generation(id, :google) == generation
  end

  test "a duplicate handle never chooses an arbitrary active account", %{conn: conn} do
    ids =
      for _ <- 1..2,
          do:
            given(
              "crm.connect_account",
              %{provider: :google, handle: "tim@apple.dev"},
              :connected_account_id
            )

    {conn, state} = start(conn)
    provider_stub()

    completed =
      conn
      |> recycle_session()
      |> get(~p"/settings/accounts/callback/google?code=c1&state=#{state}")

    assert Phoenix.Flash.get(completed.assigns.flash, :error)
    refute Enum.any?(ids, &Tokens.connected?/1)
    refute_enqueued(worker: Crm.Import.Job)
  end

  # The session the redirect wrote, carried to the next request as a browser would.
  defp recycle_session(conn) do
    session = conn.private.plug_session

    build_conn()
    |> Plug.Test.init_test_session(session)
  end
end
