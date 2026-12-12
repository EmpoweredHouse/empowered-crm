defmodule Crm.People.EraseDestroyedPerson do
  @moduledoc """
  Erases a person destroyed for good (`EhosContract.erase/3`): the log keeps that they were
  added, changed and destroyed, and no longer who they were. Erasing twice erases nothing more,
  so a second delivery is harmless.
  """

  use Crm.Contracts.People, effect: :erase_destroyed_person

  alias EhosContract.Actor

  @impl true
  def destroyed(%Destroyed{person_id: id}) do
    {:ok, _erased} =
      EhosContract.erase(:person, id, actor: Actor.reaction(:effect, :erase_destroyed_person))

    :ok
  end
end
