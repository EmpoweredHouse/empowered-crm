defmodule Crm.UnreadableViews do
  @moduledoc "Sandbox fixtures for a rollback or damaged private collection."
  alias Crm.{DirectoryViews, Repo}
  alias EhosContract.Personal

  @spec replace(String.t(), atom(), term()) :: term()
  def replace(owner, kind, sealed) do
    [before] = row(owner, kind)

    Repo.query!(
      "UPDATE directory_views SET sealed = $1 WHERE member_id = $2 AND directory = $3",
      [sealed, owner, to_string(kind)]
    )

    before
  end

  @spec row(String.t(), atom()) :: list()
  def row(owner, kind) do
    Repo.query!(
      "SELECT revision, sealed FROM directory_views WHERE member_id = $1 AND directory = $2",
      [owner, to_string(kind)]
    ).rows
  end

  @spec future(String.t(), atom()) :: map()
  def future(owner, kind) do
    {:ok, data} = DirectoryViews.read(owner, kind)
    subject = {:workspace_member, owner}
    prepared = Personal.prepare(Repo, [subject])

    {:ok, sealed} =
      Repo.transaction(fn ->
        {:ok, keys} = Personal.for_writing(Repo, prepared)

        Personal.sealer(keys, "crm.directory_views").("#{kind}.#{data.revision}", subject, %{
          version: 2,
          selected: data.selected,
          views: data.views
        })
      end)

    sealed
  end
end
