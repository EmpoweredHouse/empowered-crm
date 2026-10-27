defmodule CrmWeb.AttachmentController do
  @moduledoc """
  A file's download, behind `:signed_in`: the attachment is asked as the signed-in person
  (`crm.find_attachment`, through `CrmWeb.ContractCall`), so a person whose roles do not grant it
  gets nothing, and the bytes come from `Crm.Attachments.FileStore`. Nothing of the file is
  logged, and no cache keeps it.
  """

  use CrmWeb, :controller

  alias Crm.Attachments.FileStore
  alias CrmWeb.ContractCall

  @doc "Sends the file of the attachment `id`, or 404."
  def download(conn, %{"id" => id}) do
    with {:ok, actor} <- ContractCall.actor(conn),
         {:ok, %{} = attachment} <-
           ContractCall.query(actor, "crm.find_attachment", %{attachment_id: id}),
         bytes when is_binary(bytes) <- FileStore.bytes(attachment.file_id) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_download({:binary, bytes},
        filename: attachment.name,
        content_type: attachment.content_type || "application/octet-stream"
      )
    else
      _none -> conn |> put_status(404) |> text("No such file.")
    end
  end
end
