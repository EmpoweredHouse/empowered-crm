defmodule CrmWeb.Live.OpportunityViewsTest do
  use CrmWeb.LiveCase

  test "a recovered submission is bound to the editor and cannot create a second view", %{
    conn: conn
  } do
    {:ok, anna, _} = live(signed_in(conn, "anna"), "/opportunities")

    token =
      anna
      |> element("#view-form input[name=editor]")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("value")
      |> hd()

    input = %{"editor" => token, "stages" => ["proposal"]}
    render_submit(anna, "save-view", input)
    assert has_element?(anna, "#active-view", "Private")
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
end
