defmodule Crm.Attachments.FindAttachment do
  @moduledoc "One attachment, in the trash or not."

  use Crm.Contracts.Attachments, query: :find_attachment

  import Ecto.Query

  alias Crm.Attachments.{AttachmentsTable, Visibility}
  alias Crm.Communication
  alias Crm.ReadModels

  @impl true
  def find_attachment(%FindAttachment{attachment_id: id}, ctx) do
    Communication.snapshot(fn ->
      if Visibility.visible([id], ctx[:actor]) == [id] do
        ReadModels.row(
          AttachmentsTable.table(),
          from(r in "attachments", where: r.attachment_id == ^id),
          Row
        )
      end
    end)
  end
end
