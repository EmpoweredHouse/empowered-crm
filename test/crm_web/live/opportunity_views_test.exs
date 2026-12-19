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

  for restore <- [:retry, :rejoin] do
    test "successive unavailable rejoins preserve both writes through #{restore}", %{conn: conn} do
      anna = signed_in(conn, "anna")
      company = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
      {:ok, first, _} = live(anna, "/opportunities")

      create = %{
        "editor" => editor(first),
        "stages" => ["proposal"],
        "company" => company,
        "shared" => "true"
      }

      render_submit(first, "save-view", create)
      path = assert_patch(first)
      recovered = reconnect(anna, "/opportunities", create, unquote(restore))
      submit(recovered)
      assert_patch(recovered, path)
      assert Crm.Repo.aggregate("opportunity_views", :count) == 1

      revise = %{
        "editor" => editor(recovered),
        "stages" => ["new", "proposal"],
        "company" => company
      }

      render_submit(recovered, "save-view", revise)
      again = reconnect(anna, path, revise, unquote(restore))
      submit(again)
      assert has_element?(again, "#active-view", "Revision 2")
      assert Crm.Repo.aggregate(EhosContract.Event, :count) == 3
      refute editor(again) == revise["editor"]
      again |> form("#view-form", shared: true) |> render_submit()
      assert has_element?(again, "#active-view", "Revision 3")
    end
  end

  test "only an intact draft for this member and URL survives an outage", %{conn: conn} do
    anna = signed_in(conn, "anna")
    {:ok, first, _} = live(anna, "/opportunities")
    draft = %{"editor" => editor(first), "stages" => ["proposal"], "shared" => "true"}
    render_submit(first, "save-view", draft)
    path = assert_patch(first)
    revision = %{draft | "editor" => editor(first)}
    projection("stale")
    {:ok, view, _} = live(anna, path)
    render_change(view, "draft-view", revision)
    sealed = recovery(view)
    payload = %{"recovery" => sealed}

    for invalid <- [
          draft,
          Map.merge(payload, revision),
          Map.put(payload, "shared", "false"),
          %{"recovery" => sealed <> "!"},
          %{"recovery" => revision["editor"]},
          %{"recovery" => %{"invalid" => "x"}},
          %{"recovery" => String.duplicate("x", 8193)},
          %{revision | "editor" => sealed},
          %{revision | "shared" => ["true"]},
          %{revision | "stages" => ["unknown"]},
          %{revision | "stages" => [%{"invalid" => "x"}]},
          %{revision | "stages" => List.duplicate("new", 100)},
          Map.put(revision, "company", String.duplicate("x", 2000))
        ] do
      render_change(view, "draft-view", invalid)
      refute has_element?(view, "#view-form input")
    end

    for {member, url} <- [
          {signed_in(conn, "ben"), path},
          {anna, "/opportunities"},
          {anna, "/opportunities?view=" <> Ecto.UUID.generate()}
        ] do
      {:ok, wrong, _} = live(member, url)
      render_change(wrong, "draft-view", payload)
      refute has_element?(wrong, "#view-form input")
    end

    projection("running")
    {:ok, ready, _} = live(anna, path)
    render_submit(ready, "save-view", Map.merge(payload, revision))
    refute editor(ready) == revision["editor"]
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == 1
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
    refute has_element?(view, "#view-form input:not([name=recovery]), #view-editor, #active-view")
    refute render(view) =~ draft["editor"]

    {:ok, denied, _} =
      live(signed_in(conn, "anna", without(["crm.revise_opportunity_view"])), path)

    denied |> element("#view-form") |> render_change(%{"recovery" => recovery(view)})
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
    projection("stale")
    {:ok, pending, _} = live(signed_in(conn, "anna"), "/opportunities")
    render_change(pending, "draft-view", draft)
    payload = %{"recovery" => recovery(pending)}
    projection("running")
    limited = signed_in(conn, "anna", without(["crm.find_company"]))
    {:ok, view, _} = live(limited, "/opportunities")
    render_change(view, "draft-view", payload)
    view |> element("#view-unavailable button") |> render_click()
    assert has_element?(view, "#view-unavailable")
    refute has_element?(view, "#view-form input:not([name=recovery]), #view-editor")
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

  test "listing without resolution never offers a link that clears the table", %{conn: conn} do
    deal = given("crm.create_opportunity", %{stage: "proposal"}, :opportunity_id)

    id =
      given(
        "crm.save_opportunity_view",
        %{definition: ~s|{"stages":["proposal"]}|, shared: true},
        :opportunity_view_id
      )

    limited = signed_in(conn, "ben", without(["crm.resolve_opportunity_view"]))
    {:ok, view, _} = live(limited, "/opportunities")
    assert has_element?(view, "#opportunity-#{deal}")
    refute has_element?(view, "#view-picker a[href*='view='], #view-editor, #view-unavailable")
    {:ok, restored, _} = live(signed_in(conn, "ben"), "/opportunities")
    assert has_element?(restored, "#view-picker a[href='/opportunities?view=#{id}']")
  end

  test "company-specific views show retry during a company outage", %{conn: conn} do
    company = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
    json = Crm.OpportunityViews.Definition.encode(["proposal"], company)

    id =
      given("crm.save_opportunity_view", %{definition: json, shared: true}, :opportunity_view_id)

    key = "crm.companies:read_model:companies"
    projection("rebuilding", key)
    {:ok, view, _} = live(signed_in(conn, "ben"), "/opportunities")
    assert has_element?(view, "#view-unavailable")
    refute has_element?(view, "#view-picker, #opportunities-empty")
    projection("running", key)
    view |> element("#view-unavailable button") |> render_click()
    assert has_element?(view, "#view-picker a[href='/opportunities?view=#{id}']")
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

  defp reconnect(conn, path, draft, restore) do
    projection("stale")
    {:ok, first, _} = live(conn, path)
    render_change(first, "draft-view", draft)
    sealed = recovery(first)
    html = render(element(first, "#view-unavailable"))
    refute html =~ draft["editor"]
    refute html =~ draft["company"]
    {:ok, second, _} = live(conn, path)
    # A new socket receives only the previous document's hidden field.
    render_change(second, "draft-view", %{"recovery" => sealed, "_target" => ["recovery"]})
    assert recovery(second) == sealed
    events = Crm.Repo.aggregate(EhosContract.Event, :count)
    projection("running")
    view = restore_editor(restore, conn, path, second, sealed)
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == events
    assert editor(view) == draft["editor"]
    assert has_element?(view, "#view-form option[value='#{draft["company"]}'][selected]")

    for stage <- draft["stages"],
        do: assert(has_element?(view, "#view-form [value='#{stage}']:checked"))

    assert has_element?(view, "#view-form [name=shared]:checked") == (draft["shared"] == "true")
    view
  end

  defp restore_editor(:retry, _, _, view, _) do
    view |> element("#view-unavailable button") |> render_click()
    view
  end

  defp restore_editor(:rejoin, conn, path, _, sealed) do
    {:ok, view, _} = live(conn, path)
    render_change(view, "draft-view", %{"recovery" => sealed})
    view
  end

  defp projection(status, name \\ "crm.opportunity_views:read_model:opportunity_views") do
    Crm.Repo.insert!(
      %EhosContract.SubscriptionRecord{
        name: name,
        kind: "read_model",
        mode: "inline",
        version: "1",
        status: status
      },
      on_conflict: [set: [status: status]],
      conflict_target: :name
    )
  end

  defp recovery(view) do
    html = render(element(view, "#view-unavailable"))
    refute html =~ "proposal"
    refute html =~ "Orchid Studio"

    [token] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#view-form input[type=hidden][name=recovery]")
      |> LazyHTML.attribute("value")

    token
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
