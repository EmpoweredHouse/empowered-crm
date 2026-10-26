defmodule Crm.Notes.FindNote do
  @moduledoc "One note, in the trash or not."

  use Crm.Contracts.Notes, query: :find_note

  import Ecto.Query

  alias Crm.Notes.NotesTable
  alias Crm.ReadModels

  @impl true
  def find_note(%FindNote{note_id: id}, _ctx),
    do: ReadModels.row(NotesTable.table(), from(r in "notes", where: r.note_id == ^id), Row)
end
