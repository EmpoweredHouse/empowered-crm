defmodule CrmWeb.FilesLiveTest do
  use CrmWeb.LiveCase

  test "a member attaches a file on a company's page and finds it listed", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies/#{id}")
    view |> element("#tab-files") |> render_click()

    file =
      file_input(view, "#upload-form", :file, [
        %{name: "deck.pptx", content: "slides", type: "application/vnd.ms-powerpoint"}
      ])

    render_upload(file, "deck.pptx")
    view |> form("#upload-form") |> render_submit()

    assert view |> element("#file-list") |> render() =~ "deck.pptx"
    assert view |> element("#file-list") |> render() =~ "Presentation"
  end

  test "a member without the capability sees no upload", %{conn: conn} do
    id = given("crm.create_note", %{title: "Kick-off"}, :note_id)

    {:ok, view, _html} =
      live(signed_in(conn, "member-ann", without(["crm.attach_file"])), ~p"/notes/#{id}")

    assert has_element?(view, "#files")
    refute has_element?(view, "#upload-form")
  end

  test "a file over 25 MB is refused before it is sent", %{conn: conn} do
    id = given("crm.create_task", %{title: "Call"}, :task_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/tasks/#{id}")

    file =
      file_input(view, "#upload-form", :file, [
        %{name: "film.mp4", content: :binary.copy("x", 25 * 1024 * 1024 + 1), type: "video/mp4"}
      ])

    assert {:error, [[_ref, :too_large]]} = render_upload(file, "film.mp4")
  end
end
