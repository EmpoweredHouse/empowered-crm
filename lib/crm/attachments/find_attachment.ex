defmodule Crm.Attachments.FindAttachment do
  @moduledoc "One attachment, in the trash or not."

  use Crm.Contracts.Attachments, query: :find_attachment

  import Ecto.Query

  alias Crm.Attachments.AttachmentsTable
  alias Crm.ReadModels

  @impl true
  def find_attachment(%FindAttachment{attachment_id: id}, _ctx),
    do:
      ReadModels.row(
        AttachmentsTable.table(),
        from(r in "attachments", where: r.attachment_id == ^id),
        Row
      )
end
