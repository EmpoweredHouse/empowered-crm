defmodule Crm.Favorites do
  @moduledoc """
  A member's favorites: the records they starred, shown in their sidebar. They are the member's
  own, keyed by the session's subject, and no business fact, so no contract records them
  (docs/data-model.md, "Decisions"). A favorite keeps only what it points at; what it is called
  is read again through the queries, as the member, so a record they may no longer read, or one
  destroyed, shows nowhere.
  """

  import Ecto.Query

  alias Crm.Repo

  @kinds ~w(company person opportunity note task dashboard)

  @doc "The kinds of record a member stars."
  def kinds, do: @kinds

  @doc "The member's favorites, oldest first, as `{kind, record_id}`."
  @spec list(String.t()) :: [{String.t(), String.t()}]
  def list(member_id) do
    from(f in "favorites",
      where: f.member_id == ^member_id,
      order_by: [f.added_at, f.record_id],
      select: {f.kind, f.record_id}
    )
    |> Repo.all()
  end

  @doc "Whether the member starred the record."
  @spec favorite?(String.t(), String.t(), String.t()) :: boolean()
  def favorite?(member_id, kind, record_id),
    do: Repo.exists?(query(member_id, kind, record_id))

  @doc "Stars the record for the member; starring twice is starring once."
  @spec add(String.t(), String.t(), String.t()) :: :ok
  def add(member_id, kind, record_id) when kind in @kinds do
    Repo.insert_all(
      "favorites",
      [%{member_id: member_id, kind: kind, record_id: record_id, added_at: DateTime.utc_now()}],
      on_conflict: :nothing
    )

    :ok
  end

  @doc "Takes the star off."
  @spec remove(String.t(), String.t(), String.t()) :: :ok
  def remove(member_id, kind, record_id) do
    Repo.delete_all(query(member_id, kind, record_id))
    :ok
  end

  defp query(member_id, kind, record_id),
    do:
      from(f in "favorites",
        where: f.member_id == ^member_id and f.kind == ^kind and f.record_id == ^record_id
      )
end
