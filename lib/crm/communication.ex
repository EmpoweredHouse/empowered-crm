defmodule Crm.Communication do
  @moduledoc """
  What the email and meeting queries share: which emails and meetings are a record's, and what a
  member sees of one.

  - **A record's** are those that name the record's people: the person themselves, or the people
    of a company, as Twenty's participant targets do, plus those a member linked by hand.
  - **What a member sees** is the account's visibility, as Twenty's channels set it: everything,
    the subject alone, or only who and when. The owner sees surviving content under current grants.
  """

  import Ecto.Query

  alias Crm.{ReadModels, Repo}

  @doc "The people a record stands for: the person, or the active people of a company."
  @spec people_of(String.t()) :: [String.t()]
  def people_of(record_id) do
    people =
      from(p in "people",
        where: p.company_id == ^record_id and not p.deleted,
        select: p.person_id
      )
      |> ReadModels.repo().all()

    [record_id | people]
  end

  @doc "Apply current erasure to the final participants and sender or organizer in one batch."
  @spec surviving([{struct(), atom()}], :sender_id | :organizer_id) :: [{struct(), atom()}]
  def surviving(items, author) do
    subjects =
      for {row, _} <- items,
          id <- [Map.fetch!(row, author) | Enum.map(row.participants, & &1.correspondent_id)],
          uniq: true,
          do: {:correspondent, id}

    erased = EhosContract.Personal.erased_among(Repo, subjects)

    for {row, level} <- items do
      participants =
        for p <- row.participants do
          if {"correspondent", p.correspondent_id} in erased,
            do: %{p | handle: nil, display_name: nil},
            else: p
        end

      visibility =
        if {"correspondent", Map.fetch!(row, author)} in erased, do: :metadata, else: level

      {%{row | participants: participants}, visibility}
    end
  end

  @doc "Read candidates, sharing, links and erasure together. Respect a caller's transaction."
  @spec snapshot((-> result)) :: result when result: term()
  def snapshot(read) do
    # The sandbox owns an outer transaction even outside Repo.transact/1.
    if Repo.in_transaction?() or Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      read.()
    else
      {:ok, result} =
        Repo.transact(fn ->
          Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
          {:ok, read.()}
        end)

      result
    end
  end
end
