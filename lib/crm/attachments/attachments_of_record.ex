defmodule Crm.Attachments.AttachmentsOfRecord do
  @moduledoc "The files of a record, newest first: the active ones, or those in the trash."

  use Crm.Contracts.Attachments, query: :attachments_of_record

  import Ecto.Query

  alias Crm.Attachments.{AttachmentsTable, Visibility}
  alias Crm.Communication
  alias Crm.ReadModels

  @impl true
  def attachments_of_record(%AttachmentsOfRecord{record_id: id, in_trash: in_trash}, ctx) do
    Communication.snapshot(fn ->
      deleted = in_trash == true
      candidates = from(r in "attachments", where: r.record_id == ^id and r.deleted == ^deleted)

      ids =
        candidates
        |> select([r], r.attachment_id)
        |> ReadModels.repo().all()
        |> Visibility.visible(ctx[:actor])

      ReadModels.rows(
        AttachmentsTable.table(),
        from(r in candidates,
          where: r.attachment_id in ^ids,
          order_by: [desc: r.added_at, asc: r.attachment_id]
        ),
        Row
      )
    end)
  end
end
