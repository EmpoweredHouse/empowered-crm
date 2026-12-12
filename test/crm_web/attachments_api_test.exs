defmodule CrmWeb.AttachmentsApiTest do
  use CrmWeb.ApiCase

  alias Crm.Attachments.FileStore

  setup do
    %{token: member("member-tim")}
  end

  defp stored(bytes \\ "%PDF-1.7 contract") do
    {:ok, id} = FileStore.store(bytes, "application/pdf")
    id
  end

  test "a stored file is attached, listed, renamed, deleted, restored and destroyed with its bytes",
       %{token: token} do
    company = create(token, "crm.add_company", %{name: "Airbnb"}, "company_id")
    file = stored()

    id =
      create(
        token,
        "crm.attach_file",
        %{file_id: file, name: "contract.pdf", company_id: company},
        "attachment_id"
      )

    # The size is the stored file's: a caller cannot say it.
    conn =
      command(
        token,
        "crm.attach_file",
        %{file_id: stored(), name: "a", company_id: company, size: 1},
        Ecto.UUID.generate()
      )

    assert %{"invalid" => %{"size" => "supplied"}} = json_response(conn, 422)

    assert [%{"attachment_id" => ^id, "size" => 17, "category" => "other"}] =
             rows(query(token, "crm.attachments_of_record", %{record_id: company}))

    accepted(command(token, "crm.rename_attachment", %{attachment_id: id, name: "signed.pdf"}))
    accepted(command(token, "crm.delete_attachment", %{attachment_id: id}))
    assert [] = rows(query(token, "crm.attachments_of_record", %{record_id: company}))
    accepted(command(token, "crm.restore_attachment", %{attachment_id: id}))

    assert %{"name" => "signed.pdf"} =
             row(query(token, "crm.find_attachment", %{attachment_id: id}))

    accepted(command(token, "crm.delete_attachment", %{attachment_id: id}))
    accepted(command(token, "crm.destroy_attachment", %{attachment_id: id}))
    assert nil == row(query(token, "crm.find_attachment", %{attachment_id: id}))
    assert nil == FileStore.bytes(file)
  end

  test "a file is refused when it is not stored, already claimed, or over 25 MB", %{token: token} do
    company = create(token, "crm.add_company", %{name: "Airbnb"}, "company_id")

    attach =
      &command(
        token,
        "crm.attach_file",
        %{file_id: &1, name: "a", company_id: company},
        Ecto.UUID.generate()
      )

    assert %{"rejected" => "file_stored"} = json_response(attach.(Ecto.UUID.generate()), 422)

    file = stored()
    accepted(attach.(file))
    assert %{"rejected" => "file_stored"} = json_response(attach.(file), 422)

    big = Ecto.UUID.generate()

    Crm.Repo.insert_all("attachment_files", [
      %{
        file_id: big,
        bytes: "x",
        size: 25 * 1024 * 1024 + 1,
        sha256: "x",
        stored_at: DateTime.utc_now()
      }
    ])

    assert %{"rejected" => "at_most_25_mb"} = json_response(attach.(big), 422)
    assert {:error, :too_large} = FileStore.store(:binary.copy("x", 25 * 1024 * 1024 + 1), nil)
  end

  test "an attachment names one target", %{token: token} do
    conn =
      command(token, "crm.attach_file", %{file_id: stored(), name: "a"}, Ecto.UUID.generate())

    assert %{"rejected" => "one_target"} = json_response(conn, 422)
  end

  test "a person destroyed for good takes their files with them", %{token: token} do
    person = create(token, "crm.add_person", %{name: %{first_name: "Brian"}}, "person_id")
    file = stored()

    create(
      token,
      "crm.attach_file",
      %{file_id: file, name: "passport.png", person_id: person},
      "attachment_id"
    )

    accepted(command(token, "crm.delete_person", %{person_id: person}))
    accepted(command(token, "crm.destroy_person", %{person_id: person}))

    assert [] = rows(query(token, "crm.attachments_of_record", %{record_id: person}))
    assert nil == FileStore.bytes(file)
  end

  test "a file is downloaded only by someone who may read the attachment", %{
    conn: conn,
    token: token
  } do
    company = create(token, "crm.add_company", %{name: "Airbnb"}, "company_id")
    file = stored()

    id =
      create(
        token,
        "crm.attach_file",
        %{
          file_id: file,
          name: "contract.pdf",
          content_type: "application/pdf",
          company_id: company
        },
        "attachment_id"
      )

    download = fn capabilities ->
      session = sign_in("member-tim", capabilities)

      conn
      |> recycle()
      |> Plug.Test.init_test_session(%{EhosContract.Auth.Session.session_key() => session})
      |> get(~p"/attachments/#{id}")
    end

    conn = download.(["crm.find_attachment"])
    assert response(conn, 200) == "%PDF-1.7 contract"
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "contract.pdf"

    assert download.([]) |> response(404)
  end
end
