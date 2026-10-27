defmodule Crm.Attachments.AttachmentsOfRecord do
  @moduledoc "The files of a record, newest first: the active ones, or those in the trash."

  use Crm.Contracts.Attachments, query: :attachments_of_record

  import Ecto.Query

  alias Crm.Attachments.AttachmentsTable
  alias Crm.ReadModels

  @impl true
  def attachments_of_record(%AttachmentsOfRecord{record_id: id, in_trash: in_trash}, _ctx) do
    deleted = in_trash == true

    ReadModels.rows(
      AttachmentsTable.table(),
      from(r in "attachments",
        where: r.record_id == ^id and r.deleted == ^deleted,
        order_by: [desc: r.added_at, asc: r.attachment_id]
      ),
      Row
    )
  end
end
