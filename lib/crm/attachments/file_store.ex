defmodule Crm.Attachments.FileStore do
  @moduledoc """
  The bytes of the attached files, in the application's table `attachment_files`, never in the
  log. A page stores a file first, and `attach_file` claims it by its id; what the command says
  of it, its size and checksum, the host reads here (`Crm.Supplier`). A file is deleted when its
  attachment, or the record it is attached to, is destroyed for good (`AttachmentsTable`).

  A file no attachment claims is one whose upload was left unfinished.
  """

  import Ecto.Query

  alias Crm.ReadModels

  @max_size 25 * 1024 * 1024

  @doc "The largest file stored: 25 MB."
  @spec max_size() :: pos_integer()
  def max_size, do: @max_size

  @doc "Stores `bytes`, and answers the id an attachment claims them by."
  @spec store(binary(), String.t() | nil) :: {:ok, String.t()} | {:error, :too_large}
  def store(bytes, _content_type) when byte_size(bytes) > @max_size, do: {:error, :too_large}

  def store(bytes, content_type) when is_binary(bytes) do
    id = Ecto.UUID.generate()

    ReadModels.repo().insert_all("attachment_files", [
      %{
        file_id: id,
        bytes: bytes,
        size: byte_size(bytes),
        sha256: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower),
        content_type: content_type,
        stored_at: DateTime.utc_now()
      }
    ])

    {:ok, id}
  end

  @doc "A stored file's size and checksum, without its bytes, or nil."
  @spec info(String.t() | nil) :: %{size: non_neg_integer(), sha256: String.t()} | nil
  def info(nil), do: nil

  def info(id) do
    from(f in "attachment_files",
      where: f.file_id == ^id,
      select: %{size: f.size, sha256: f.sha256}
    )
    |> ReadModels.repo().one()
  end

  @doc "Whether an attachment already claims the file."
  @spec claimed?(String.t()) :: boolean()
  def claimed?(id),
    do: from(a in "attachments", where: a.file_id == ^id) |> ReadModels.repo().exists?()

  @doc "A stored file's bytes, or nil."
  @spec bytes(String.t()) :: binary() | nil
  def bytes(id),
    do:
      from(f in "attachment_files", where: f.file_id == ^id, select: f.bytes)
      |> ReadModels.repo().one()

  @doc "Deletes the stored files `ids`."
  @spec delete([String.t()]) :: :ok
  def delete(ids) do
    from(f in "attachment_files", where: f.file_id in ^ids) |> ReadModels.repo().delete_all()
    :ok
  end
end
