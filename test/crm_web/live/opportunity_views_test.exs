defmodule CrmWeb.Live.OpportunityViewsTest do
  use CrmWeb.LiveCase

  test "reconnecting restores the rendered draft and retries each write only once", %{conn: conn} do
    conn = signed_in(conn, "anna")
    {:ok, first, _} = live(conn, "/opportunities")
    create = %{"editor" => editor(first), "stages" => ["proposal"], "shared" => "true"}
    render_submit(first, "save-view", create)
    path = assert_patch(first)

    {:ok, recovered, _} = live(conn, "/opportunities")
    recover(recovered, create)
    assert has_element?(recovered, "#view-form [name=shared]:checked")
    submit(recovered)
    assert_patch(recovered, path)
    assert Crm.Repo.aggregate("opportunity_views", :count) == 1

    revise = %{"editor" => editor(recovered), "stages" => ["new"]}
    render_submit(recovered, "save-view", revise)
    assert has_element?(recovered, "#active-view", "Revision 2")
    {:ok, again, _} = live(conn, path)
    recover(again, revise)
    submit(again)
    assert has_element?(again, "#active-view", "Revision 2")
    refute editor(again) == revise["editor"]
    again |> form("#view-form", shared: true) |> render_submit()
    assert has_element?(again, "#active-view", "Revision 3")
  end

  test "an unavailable rejoin accepts recovery without rendering the pending editor", %{
    conn: conn
  } do
    anna = signed_in(conn, "anna")
    {:ok, first, _} = live(anna, "/opportunities")
    first |> form("#view-form", stages: ["proposal"]) |> render_submit()
    path = assert_patch(first)
    draft = %{"editor" => editor(first), "stages" => ["new"], "shared" => "true"}
    render_submit(first, "save-view", draft)

    event =
      Crm.Repo.get_by!(EhosContract.Event, stream_version: 2) |> EhosContract.Consumer.decode!()

    Crm.OpportunityViews.reset()
    {:ok, view, _} = live(anna, path)
    assert has_element?(view, "#view-unavailable form#view-form[hidden][phx-change=draft-view]")
    view |> element("#view-form") |> render_change(draft)
    view |> element("#view-unavailable button") |> render_click()
    refute has_element?(view, "#view-form input, #view-editor, #active-view")
    refute render(view) =~ draft["editor"]

    {:ok, denied, _} =
      live(signed_in(conn, "anna", without(["crm.revise_opportunity_view"])), path)

    denied |> element("#view-form") |> render_change(draft)
    :ok = Crm.OpportunityViews.opportunity_view_revised(event)
    denied |> element("#view-unavailable button") |> render_click()
    refute has_element?(denied, "#view-form, #view-editor")
    refute render(denied) =~ draft["editor"]
    view |> element("#view-unavailable button") |> render_click()
    assert editor(view) == draft["editor"]
    submit(view)
    assert has_element?(view, "#active-view", "Revision 2")
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == 2
  end

  test "toolbar recovery after the editor keeps its key until navigation", %{conn: conn} do
    anna = signed_in(conn, "anna")
    path = "/opportunities?q=Spring&stage=new"
    {:ok, first, _} = live(anna, path)
    draft = %{"editor" => editor(first), "stages" => ["proposal"]}
    {:ok, view, _} = live(anna, path)
    recover(view, draft)
    render_change(view, "search", %{"q" => "Spring"})
    render_change(view, "filter", %{"stage" => "new", "company" => ""})
    assert editor(view) == draft["editor"]
    render_change(view, "search", %{"q" => "Studio"})
    assert assert_patch(view) =~ "q=Studio"
    render_change(view, "filter", %{"stage" => "meeting"})
    assert assert_patch(view) =~ "stage=meeting"
    refute editor(view) == draft["editor"]
  end

  test "retry cannot restore a draft with a company the member can no longer read", %{conn: conn} do
    company = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
    {:ok, first, _} = live(signed_in(conn, "anna"), "/opportunities")
    draft = %{"editor" => editor(first), "stages" => ["proposal"], "company" => company}
    limited = signed_in(conn, "anna", without(["crm.find_company"]))
    {:ok, view, _} = live(limited, "/opportunities")
    render_change(view, "draft-view", draft)
    view |> element("#view-unavailable button") |> render_click()
    assert has_element?(view, "#view-unavailable")
    refute has_element?(view, "#view-form input, #view-editor")
    refute render(view) =~ draft["editor"]
    refute render(element(view, "#view-unavailable")) =~ company
  end

  test "when the projection disappears after the write, retry resolves the same view", %{
    conn: conn
  } do
    {:ok, view, _} = live(signed_in(conn, "anna"), "/opportunities")
    token = editor(view)
    ref = make_ref()

    :ok =
      :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.interrupt_projection/4, view.pid)

    on_exit(fn -> :telemetry.detach(ref) end)
    view |> form("#view-form", stages: ["proposal"], shared: true) |> render_submit()
    refute has_element?(view, "#active-view")
    assert editor(view) == token
    assert has_element?(view, "#view-form [name=shared]:checked")
    event = Crm.Repo.one!(EhosContract.Event) |> EhosContract.Consumer.decode!()
    :ok = Crm.OpportunityViews.opportunity_view_saved(event)
    submit(view)
    assert has_element?(view, "#active-view", "Revision 1")
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == 1

    revision_token = editor(view)
    view |> form("#view-form", stages: ["new"]) |> render_submit()
    assert has_element?(view, "#view-unavailable")

    revised =
      Crm.Repo.get_by!(EhosContract.Event, stream_version: 2) |> EhosContract.Consumer.decode!()

    :ok = Crm.OpportunityViews.opportunity_view_revised(revised)
    view |> element("#view-unavailable button") |> render_click()
    assert editor(view) == revision_token
    submit(view)
    assert has_element?(view, "#active-view", "Revision 2")
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == 2
  end

  def interrupt_projection(_, _, %{query: "INSERT INTO \"opportunity_views\"" <> _}, pid)
      when pid == self(),
      do: Crm.OpportunityViews.reset()

  def interrupt_projection(_, _, _, _), do: :ok

  test "a recovered edit cannot overwrite a newer revision or reuse a committed key for new input",
       %{conn: conn} do
    anna = signed_in(conn, "anna")
    {:ok, first, _} = live(anna, "/opportunities")
    first |> form("#view-form", stages: ["proposal"]) |> render_submit()
    path = assert_patch(first)
    {:ok, other, _} = live(anna, path)
    stale = %{"editor" => editor(other), "stages" => ["new"]}
    committed = %{"editor" => editor(first), "stages" => ["meeting"]}
    render_submit(first, "save-view", committed)
    assert has_element?(first, "#active-view", "Revision 2")

    for draft <- [stale, %{committed | "stages" => ["new"]}] do
      {:ok, view, _} = live(anna, path)
      recover(view, draft)
      submit(view)
      assert editor(view) == draft["editor"]
      assert has_element?(view, "#active-view", "Revision 2")
      assert has_element?(view, "#active-view", "Meeting")
    end

    {:ok, denied, _} =
      live(signed_in(conn, "anna", without(["crm.revise_opportunity_view"])), path)

    render_change(denied, "draft-view", stale)
    render_submit(denied, "save-view", stale)
    refute has_element?(denied, "#view-form")
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == 2
  end

  test "a refused save keeps the rendered draft and key", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn, "anna"), "/opportunities")
    token = editor(view)
    view |> form("#view-form", shared: true) |> render_submit()
    assert editor(view) == token
    assert has_element?(view, "#view-form [name=shared]:checked")
  end

  test "a recovered submission is bound to the editor and cannot create a second view", %{
    conn: conn
  } do
    {:ok, anna, _} = live(signed_in(conn, "anna"), "/opportunities")

    {:ok, second, _} = live(signed_in(conn, "anna"), "/opportunities")
    token = editor(anna)
    input = %{"editor" => token, "stages" => ["proposal"]}
    render_submit(anna, "save-view", input)
    assert has_element?(anna, "#active-view", "Private")
    render_submit(anna, "save-view", %{input | "editor" => editor(second)})
    assert Crm.Repo.aggregate("opportunity_views", :count) == 1
    render_submit(anna, "save-view", input)
    assert has_element?(anna, "#active-view", "Revision 1")
    assert Crm.Repo.aggregate("opportunity_views", :count) == 1
    {:ok, ben, _} = live(signed_in(conn, "ben"), "/opportunities")
    render_submit(ben, "save-view", input)
    refute has_element?(ben, "#active-view")
    assert Crm.Repo.aggregate("opportunity_views", :count) == 1
  end

  test "an inaccessible shared filter never renders a misleading empty list", %{conn: conn} do
    id =
      given(
        "crm.save_opportunity_view",
        %{definition: ~s|{"stages":["proposal"]}|, shared: true},
        :opportunity_view_id
      )

    path = "/opportunities?view=" <> id
    {:ok, view, _} = live(signed_in(conn, "ben", without(["crm.find_opportunity"])), path)
    view |> element("#view-unavailable button") |> render_click()
    assert has_element?(view, "#view-unavailable")
    refute has_element?(view, "#opportunities-empty")
    refute has_element?(view, "#page-count")
    {:ok, restored, _} = live(signed_in(conn, "ben"), path)
    assert has_element?(restored, "#active-view")
    assert has_element?(restored, "#opportunities-empty")
    refute has_element?(restored, "#view-editor")
  end

  defp editor(view) do
    view
    |> element("#view-form input[name=editor]")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("value")
    |> hd()
  end

  defp recover(view, draft) do
    view |> element("#view-form") |> render_change(draft)
    assert editor(view) == draft["editor"]
    assert has_element?(view, "#view-form [value='#{hd(draft["stages"])}']:checked")
  end

  defp submit(view), do: view |> form("#view-form") |> render_submit()
end
