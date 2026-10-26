defmodule Crm.Notes.NotesOfRecord do
  @moduledoc "The notes linked to a company, a person or an opportunity, newest first; none in the trash."

  use Crm.Contracts.Notes, query: :notes_of_record

  import Ecto.Query

  alias Crm.Notes.NotesTable
  alias Crm.ReadModels

  @impl true
  def notes_of_record(%NotesOfRecord{record_id: id}, _ctx) do
    ReadModels.rows(
      NotesTable.table(),
      from(r in "notes",
        where: not r.deleted and fragment("? = ANY(?)", ^id, r.record_ids),
        order_by: [desc: r.added_at, asc: r.note_id]
      ),
      Row
    )
  end
end
