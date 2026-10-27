defmodule Crm.Notes.NotesTable do
  @moduledoc """
  The read model `notes`: one row per note, with the records it is linked to, as Twenty's note
  and noteTarget tables hold them together.
  """

  use Crm.Contracts.Notes, read_model: :notes

  import Ecto.Query

  alias Crm.{Links, ReadModels}

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Notes,
      read_model: :notes,
      table: "notes",
      key: :note_id,
      columns: &%{record_ids: Links.ids(&1), added_at: &1.added_at, deleted: &1.deleted_at != nil}
    }

  @impl true
  def created(%Created{} = event) do
    at = ReadModels.at(event)

    ReadModels.put(
      table(),
      ReadModels.take(event, [:note_id, :title, :body])
      |> Map.merge(Links.none())
      |> Map.merge(%{added_at: at, changed_at: at, deleted_at: nil})
    )
  end

  @impl true
  def edited(%Edited{} = event),
    do: change(event, &Map.merge(&1, ReadModels.take(event, [:title, :body])))

  @impl true
  def linked(%Linked{} = event), do: change(event, &Links.change(&1, event, :add))

  @impl true
  def unlinked(%Unlinked{} = event), do: change(event, &Links.change(&1, event, :remove))

  @impl true
  def deleted(%Deleted{} = event), do: change(event, &%{&1 | deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, &%{&1 | deleted_at: nil})

  @impl true
  def destroyed(%Destroyed{} = event), do: ReadModels.delete(table(), event.note_id)

  # A destroyed record is no longer among those a note is linked to.
  @impl true
  def company_destroyed(event), do: forget_record(:company_ids, event.company_id)
  @impl true
  def person_destroyed(event), do: forget_record(:person_ids, event.person_id)
  @impl true
  def opportunity_destroyed(event), do: forget_record(:opportunity_ids, event.opportunity_id)

  defp forget_record(list, id) do
    ReadModels.update_all(
      table(),
      from(r in "notes", where: fragment("? = ANY(?)", ^id, r.record_ids)),
      &Map.update!(&1, list, fn ids -> ids -- [id] end)
    )
  end

  @impl true
  def reset, do: ReadModels.reset(table())

  defp change(event, fun) do
    ReadModels.update(table(), event.note_id, fn row ->
      row |> fun.() |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end
