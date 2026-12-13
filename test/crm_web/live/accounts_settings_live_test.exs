defmodule CrmWeb.AccountsSettingsLiveTest do
  use CrmWeb.LiveCase
  use Oban.Testing, repo: Crm.Repo

  test "a member with no account sees none, and blocks an address and unblocks it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(signed_in(conn), ~p"/settings/accounts")
    assert has_element?(view, "#accounts-empty")
    assert has_element?(view, "#blocklist-empty")

    view |> form("#block-form", block: %{handle: "@spam.example"}) |> render_submit()
    assert view |> element("#blocked") |> render() =~ "@spam.example"
    refute has_element?(view, "#blocklist-empty")

    view |> element("#blocked button[aria-label='Unblock @spam.example']") |> render_click()
    refute view |> element("#blocked") |> render() =~ "@spam.example"
  end

  test "a member without the capability sees no form to block", %{conn: conn} do
    {:ok, view, _html} =
      live(signed_in(conn, "member-ann", without(["crm.block_handle"])), ~p"/settings/accounts")

    refute has_element?(view, "#block-form")
  end

  test "a stale settings tab cannot queue a disconnected account", %{conn: conn} do
    actor = EhosContract.Actor.credential("member-tim", member_capabilities())

    {:ok, receipt} =
      CrmWeb.ContractCall.command(actor, "crm.connect_account", %{
        provider: :google,
        handle: "tim@apple.dev"
      })

    id = receipt.identity.connected_account_id
    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")

    {:ok, _} =
      CrmWeb.ContractCall.command(actor, "crm.disconnect_account", %{connected_account_id: id})

    render_click(view, "sync", %{"id" => id})
    refute Crm.Repo.exists?(Oban.Job)
  end

  test "each personal read exposes only its own destination and content", %{conn: conn} do
    {:ok, accounts, _} =
      live(
        signed_in(conn, "reader", ["crm.connected_accounts_of_member"]),
        ~p"/settings/accounts"
      )

    assert has_element?(accounts, "#settings-accounts")
    assert has_element?(accounts, "#accounts-empty")
    refute has_element?(accounts, "#blocklist")
    refute has_element?(accounts, "#settings-blocklist")
    refute has_element?(accounts, "#connect")

    {:ok, blocked, _} =
      live(signed_in(conn, "reader", ["crm.blocklist_of_member"]), ~p"/settings/accounts")

    assert has_element?(blocked, "#settings-blocklist")
    assert has_element?(blocked, "#blocklist-empty")
    refute has_element?(blocked, "#settings-accounts")
    refute has_element?(blocked, "#accounts-empty")
    refute has_element?(blocked, "#block-form")
  end

  test "settings returns to the permitted filtered list and keeps both sections reachable", %{
    conn: conn
  } do
    member = signed_in(conn)
    {:ok, list, _} = live(member, ~p"/people")
    list |> form("#people-toolbar-search", q: "West") |> render_change()
    path = assert_patch(list)
    member = put_connect_params(member, %{"_live_referer" => "http://localhost" <> path})

    {:ok, view, _} = live(member, ~p"/settings/accounts")
    assert has_element?(view, "#settings-accounts[href='#connected-accounts']")
    assert has_element?(view, "#settings-blocklist[href='#blocklist']")
    assert has_element?(view, "#settings-access[href='/access']")
    refute has_element?(view, "#settings-workspace, #settings-developer")

    assert {:ok, returned, _} =
             view
             |> element("#settings-return")
             |> render_click()
             |> follow_redirect(member, path)

    assert has_element?(returned, "#people-toolbar-search input[value=West]")
  end

  test "a direct visit without either read has no settings controls or guessed return", %{
    conn: conn
  } do
    member =
      signed_in(conn, "reader", ["crm.block_handle", "crm.connect_account"])
      |> put_connect_params(%{"_live_referer" => "https://example.invalid/companies"})

    {:ok, view, _} = live(member, ~p"/settings/accounts")
    assert has_element?(view, "#settings-denied")
    assert has_element?(view, "#settings-return[href='/']")

    refute has_element?(
             view,
             "#nav-settings, #settings-personal, #accounts-empty, #blocklist, #connect, #block-form"
           )
  end

  test "an unavailable section can be read again without repeating a command", %{conn: conn} do
    for {query, section, other} <- [
          {"crm.connected_accounts_of_member", "accounts", "blocklist"},
          {"crm.blocklist_of_member", "blocklist", "accounts"}
        ] do
      Hammox.stub(CrmWeb.RecordQueryMock, :read, fn
        _, ^query, _ -> {:error, :ehos_unavailable}
        actor, name, params -> CrmWeb.RecordQueryImpl.read(actor, name, params)
      end)

      {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")
      assert has_element?(view, "#retry-#{section}")
      refute has_element?(view, "##{section}-empty")
      assert has_element?(view, "##{other}-empty")
      refute has_element?(view, if(section == "accounts", do: "#connect", else: "#block-form"))
      Hammox.stub_with(CrmWeb.RecordQueryMock, CrmWeb.RecordQueryImpl)
      view |> element("#retry-#{section}") |> render_click()
      assert has_element?(view, "##{section}-empty")
      refute has_element?(view, "#retry-#{section}")
      refute_enqueued(worker: Crm.Import.Job)
    end
  end

  test "a cancelled account read leaves the blocklist usable and retry only reads", %{conn: conn} do
    id = connected_account()
    fail_read("crm.connected_accounts_of_member", "57014")
    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")

    assert has_element?(view, "#block-form")
    refute has_element?(view, "#accounts-empty, #connect, #sync-#{id}")
    refute has_element?(view, "main", "private detail")
    Hammox.stub_with(CrmWeb.RecordQueryMock, CrmWeb.RecordQueryImpl)
    view |> element("#retry-accounts") |> render_click()
    assert has_element?(view, "#sync-#{id}")
    refute has_element?(view, "#retry-accounts")
    refute_enqueued(worker: Crm.Import.Job)
  end

  test "a cancelled blocklist read leaves accounts usable and retry restores entries", %{
    conn: conn
  } do
    id = connected_account()
    given("crm.block_handle", %{handle: "@blocked.example"})
    fail_read("crm.blocklist_of_member", "57014")
    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")

    assert has_element?(view, "#sync-#{id}")
    refute has_element?(view, "#blocklist-empty, #block-form")
    refute has_element?(view, "main", "private detail")
    Hammox.stub_with(CrmWeb.RecordQueryMock, CrmWeb.RecordQueryImpl)
    view |> element("#retry-blocklist") |> render_click()
    assert has_element?(view, "#blocked li", "@blocked.example")
    refute has_element?(view, "#retry-blocklist")
    refute_enqueued(worker: Crm.Import.Job)
  end

  test "a dropped connection on mount and retry preserves the other section", %{conn: conn} do
    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn
      _, "crm.connected_accounts_of_member", _ ->
        raise DBConnection.ConnectionError, "private detail"

      actor, name, params ->
        CrmWeb.RecordQueryImpl.read(actor, name, params)
    end)

    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")
    view |> element("#retry-accounts") |> render_click()
    assert has_element?(view, "#block-form")
    refute has_element?(view, "main", "private detail")
    Hammox.stub_with(CrmWeb.RecordQueryMock, CrmWeb.RecordQueryImpl)
    view |> element("#retry-accounts") |> render_click()
    assert has_element?(view, "#accounts-empty")
    refute_enqueued(worker: Crm.Import.Job)
  end

  test "server shutdown and connection failure isolate the blocklist", %{conn: conn} do
    for code <- ~w(57P01 57P02 57P03 53300 08006) do
      fail_read("crm.blocklist_of_member", code)
      {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")
      assert has_element?(view, "#retry-blocklist")
      assert has_element?(view, "#accounts-empty")
      refute has_element?(view, "main", "private detail")
    end
  end

  test "a query programming error still reaches the caller", %{conn: conn} do
    fail_read("crm.connected_accounts_of_member", "42703")
    member = signed_in(conn)
    assert_raise Postgrex.Error, fn -> CrmWeb.Live.AccountSettings.read(member) end
  end

  test "only an accepted block replaces the input and clears the previous error", %{conn: conn} do
    given("crm.block_handle", %{handle: "@blocked.example"})
    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")
    view |> form("#block-form", block: %{handle: "@blocked.example"}) |> render_submit()
    assert has_element?(view, "#flash-error")
    assert has_element?(view, "#block-form #block_handle")
    view |> form("#block-form", block: %{handle: "@another.example"}) |> render_submit()
    refute has_element?(view, "#flash-error, #block_handle")
    assert has_element?(view, "#block-form input[value=''][phx-mounted]")
    assert has_element?(view, "#flash-info", "Blocked")
    assert has_element?(view, "#blocked button[aria-label='Unblock @another.example']")
    view |> form("#block-form", block: %{handle: "@another.example"}) |> render_submit()
    assert has_element?(view, "#flash-error")
    refute has_element?(view, "#flash-info")
  end

  test "a scoped refusal after retry removes only the denied section", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")

    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn _, "crm.connected_accounts_of_member", _ ->
      {:error, :outside_scope}
    end)
    |> Hammox.stub_with(CrmWeb.RecordQueryImpl)

    render_click(view, "retry_settings", %{})
    refute has_element?(view, "#settings-accounts, #connect, #accounts-empty, #retry-accounts")
    assert has_element?(view, "#blocklist")
  end

  test "configuration and disconnect grants are independent of sync and reauthorization", %{
    conn: conn
  } do
    id = connected_account()
    given("crm.block_handle", %{handle: "@blocked.example"})
    grants = without(~w(crm.configure_mail crm.disconnect_account crm.unblock_handle))
    {:ok, view, _} = live(signed_in(conn, "member-tim", grants), ~p"/settings/accounts")
    assert has_element?(view, "#calendar-#{id}")
    assert has_element?(view, "#reauthorize-#{id}")
    assert has_element?(view, "#sync-#{id}")
    refute has_element?(view, "#mail-#{id}, #connect, #disconnect-#{id}, #blocked button")

    grants = without(~w(crm.configure_calendar crm.connect_account))
    {:ok, view, _} = live(signed_in(conn, "member-tim", grants), ~p"/settings/accounts")
    assert has_element?(view, "#mail-#{id}")
    refute has_element?(view, "#calendar-#{id}, #connect, #reauthorize-#{id}")
  end

  test "failed mail sync can be queued again before returning to the workspace", %{conn: conn} do
    id = connected_account()
    {:ok, run} = Crm.Import.Run.start(id, :mail)
    {:ok, :saved} = Crm.Import.Sync.failed(run, {:provider_down, "private response"})
    member = signed_in(conn)
    {:ok, view, _} = live(member, ~p"/settings/accounts")
    assert has_element?(view, "#account-#{id}", "UTC (provider down)")
    refute has_element?(view, "#account-#{id}", "private response")
    render_click(view, "sync", %{"id" => "unknown"})
    assert has_element?(view, "#flash-error")
    view |> element("#sync-#{id}") |> render_click()
    assert has_element?(view, "#flash-info", "Sync requested")
    view |> element("#sync-#{id}") |> render_click()
    assert has_element?(view, "#flash-info", "Recent requests may be combined")
    assert length(all_enqueued(worker: Crm.Import.Job)) == 2
    refute has_element?(view, "#flash-error")
    assert has_element?(view, "#account-#{id}", "Last mail sync")
    assert has_element?(view, "#account-#{id}", "provider down")

    for kind <- ~w(mail calendar) do
      assert_enqueued(worker: Crm.Import.Job, args: %{connected_account_id: id, kind: kind})
    end

    {:ok, :saved} = Crm.Import.Sync.done(run, "next")
    {:ok, restored, _} = live(member, ~p"/settings/accounts")
    assert has_element?(restored, "#account-#{id}", "Last mail sync: Synced")
    assert has_element?(restored, "#account-#{id}", "UTC")
    refute has_element?(restored, "#account-#{id}", "provider down")

    assert {:ok, _, _} =
             restored
             |> element("#settings-return")
             |> render_click()
             |> follow_redirect(member, ~p"/companies")
  end

  test "a lost session cannot restore account controls through retry", %{conn: conn} do
    member = signed_in(conn)
    {:ok, view, _} = live(member, ~p"/settings/accounts")

    EhosContract.Auth.Testing.sign_out(
      get_session(member, EhosContract.Auth.Session.session_key())
    )

    render_click(view, "retry_settings", %{})
    assert_redirect(view, "/auth/ehos/sign-in")
  end

  test "a member saves both channel preferences and disconnects", %{conn: conn} do
    id = connected_account()
    {:ok, view, _} = live(signed_in(conn), ~p"/settings/accounts")

    for channel <- ~w(mail calendar) do
      view
      |> form("##{channel}-#{id}", visibility: "metadata", contact_policy: "none")
      |> render_submit()

      assert has_element?(
               view,
               "##{channel}-#{id} select[name=contact_policy] option[selected][value=none]"
             )
    end

    view |> element("#disconnect-#{id}") |> render_click()
    assert has_element?(view, "#accounts-empty")
    refute Crm.Accounts.Tokens.connected?(id)
  end

  defp fail_read(query, code) do
    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn
      _, ^query, _ ->
        raise Postgrex.Error,
          postgres: %{code: code, message: "private detail", severity: "ERROR"}

      actor, name, params ->
        CrmWeb.RecordQueryImpl.read(actor, name, params)
    end)
  end

  defp connected_account do
    id =
      given(
        "crm.connect_account",
        %{provider: :google, handle: "tim@example.test"},
        :connected_account_id
      )

    :ok = Crm.ProviderFixture.bind(id, :google)
    :ok = Crm.Accounts.Tokens.put(id, :google, %{access_token: "fixture"})
    id
  end
end
