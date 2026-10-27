defmodule Crm.Notes.ListNotes do
  @moduledoc "Every note, newest first: the active ones, or those in the trash."

  use Crm.Contracts.Notes, query: :list_notes

  import Ecto.Query

  alias Crm.Notes.NotesTable
  alias Crm.ReadModels

  @impl true
  def list_notes(%ListNotes{in_trash: in_trash}, _ctx) do
    deleted = in_trash == true

    ReadModels.rows(
      NotesTable.table(),
      from(r in "notes",
        where: r.deleted == ^deleted,
        order_by: [desc: r.added_at, asc: r.note_id]
      ),
      Row
    )
  end
end
