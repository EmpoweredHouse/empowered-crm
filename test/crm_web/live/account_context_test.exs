defmodule CrmWeb.AccountContextTest do
  use CrmWeb.LiveCase
  alias Crm.Repo

  setup do
    id = given("crm.add_company", %{name: "Example"}, :company_id)
    %{id: id, path: "/companies/" <> id}
  end

  defp submission(view, field) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#account-#{field} input[type=hidden]")
    |> LazyHTML.attribute("value")
    |> hd()
  end

  test "separate drafts, duplicate retries, stale conflict and deliberate reload", %{
    conn: conn,
    path: path,
    id: id
  } do
    {:ok, v, html} = live(signed_in(conn), path)
    assert :binary.match(html, "account-warning") < :binary.match(html, "account-brief_brief")
    token = submission(v, "brief")
    v |> form("#account-brief", account_context: %{brief: "May"}) |> render_change()
    v |> form("#account-tags", account_context: %{tags: " Local \nlocal"}) |> render_submit()
    assert submission(v, "brief") == token
    assert has_element?(v, "#account-brief textarea", "May")
    v |> form("#account-brief", account_context: %{brief: "May"}) |> render_submit()
    refute submission(v, "brief") == token
    before = Repo.aggregate(EhosContract.Event, :count)
    {:ok, again, _} = live(signed_in(conn), path)

    assert render_submit(again, "save-account", %{
             "account_context" => %{"submission" => token, "brief" => "Changed"}
           }) =~ "Already submitted"

    assert Repo.aggregate(EhosContract.Event, :count) == before
    assert has_element?(again, "#account-brief textarea", "May")
    given("crm.set_account_brief", %{company_id: id, expected_revision: 1, brief: "June"})
    v |> form("#account-brief", account_context: %{brief: "Draft"}) |> render_submit()
    assert has_element?(v, "#account-context [role=status]", "revision")
    assert has_element?(v, "#account-brief textarea", "Draft")
    v |> element("#account-brief [phx-click=reload-account]") |> render_click()
    assert has_element?(v, "#account-brief textarea", "June")
  end

  test "a form opened before ciphertext loss cannot overwrite the damaged context", %{
    conn: conn,
    path: path,
    id: id
  } do
    given("crm.set_account_brief", %{company_id: id, expected_revision: 0, brief: "May"})
    {:ok, view, _} = live(signed_in(conn), path)
    before = Repo.aggregate(EhosContract.Event, :count)
    import Ecto.Query

    {1, _} =
      Repo.update_all(from(c in "account_contexts", where: c.company_id == ^id),
        set: [brief: nil]
      )

    ExUnit.CaptureLog.capture_log(fn ->
      view |> form("#account-brief", account_context: %{brief: "June"}) |> render_submit()
      assert Repo.aggregate(EhosContract.Event, :count) == before
      {:ok, fresh, _} = live(signed_in(conn), path)
      refute has_element?(fresh, "#account-brief")
    end)
  end

  test "one tag per line preserves embedded line breaks and literal escapes on resubmission", %{
    conn: conn,
    path: path,
    id: id
  } do
    labels = ["First\nSecond", "Third\\nFourth"]
    given("crm.set_account_tags", %{company_id: id, tags: labels, expected_revision: 0})
    {:ok, v, _} = live(signed_in(conn), path)
    v |> form("#account-tags") |> render_submit()
    assert Crm.Companies.AccountContexts.find(id).tags == labels
  end

  test "each action and both reads govern the page and a retry", %{conn: conn, path: path, id: id} do
    given("crm.set_account_brief", %{company_id: id, expected_revision: 0, brief: "BriefCanary"})
    {:ok, writer, _} = live(signed_in(conn), path)

    for {field, name} <- [
          {"brief", "crm.set_account_brief"},
          {"tags", "crm.set_account_tags"},
          {"rating", "crm.set_account_rating"},
          {"clear", "crm.clear_account_rating"}
        ] do
      {:ok, v, _} = live(signed_in(conn, "member-tim", without([name])), path)
      refute has_element?(v, "#account-#{field}")
      params = %{"account_context" => %{"submission" => submission(writer, field), field => "1"}}
      before = Repo.aggregate(EhosContract.Event, :count)
      render_submit(v, "save-account", params)
      assert Repo.aggregate(EhosContract.Event, :count) == before
    end

    {:ok, hidden, html} =
      live(signed_in(conn, "reader", without(["crm.find_account_context"])), path)

    refute has_element?(hidden, "#account-context")
    refute html =~ "BriefCanary"

    assert {:error, {:live_redirect, _}} =
             live(signed_in(conn, "reader", without(["crm.find_company"])), path)
  end
end
