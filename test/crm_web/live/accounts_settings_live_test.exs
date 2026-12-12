defmodule CrmWeb.AccountsSettingsLiveTest do
  use CrmWeb.LiveCase

  test "a member with no account sees none, and blocks an address and unblocks it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(signed_in(conn), ~p"/settings/accounts")
    assert has_element?(view, "#accounts-empty")
    assert has_element?(view, "#blocklist-empty")

    view |> form("#block-form", block: %{handle: "@spam.example"}) |> render_submit()
    assert view |> element("#blocked") |> render() =~ "@spam.example"
    refute has_element?(view, "#blocklist-empty")

    view |> element("#blocked button[aria-label=Unblock]") |> render_click()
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
end
