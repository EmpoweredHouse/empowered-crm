defmodule Crm.Communication do
  @moduledoc """
  What the email and meeting queries share: which emails and meetings are a record's, and what a
  member sees of one.

  - **A record's** are those that name the record's people: the person themselves, or the people
    of a company, as Twenty's participant targets do, plus those a member linked by hand.
  - **What a member sees** is the account's visibility, as Twenty's channels set it: everything,
    the subject alone, or only who and when. The member who owns the account sees everything.
  """

  import Ecto.Query

  alias Crm.ReadModels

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

  @doc "Each connected account's owner and visibilities, by its id."
  @spec accounts([String.t()]) :: %{String.t() => map()}
  def accounts(ids) do
    from(a in "connected_accounts",
      where: a.connected_account_id in ^Enum.uniq(ids),
      select: {a.connected_account_id, a.owner_id, a.data}
    )
    |> ReadModels.repo().all()
    |> Map.new(fn {id, owner, data} ->
      {id,
       %{
         owner_id: owner,
         mail: data["mail_visibility"],
         calendar: data["calendar_visibility"]
       }}
    end)
  end

  @doc """
  Whether `actor` sees an item of `account` whole, or what of it: `:everything`, `:subject` or
  `:metadata`, by the visibility named `kind` (`:mail` or `:calendar`). An account that is gone,
  disconnected, shares what was shared by default, everything.
  """
  @spec seen(map() | nil, atom(), term()) :: :everything | :subject | :metadata
  def seen(nil, _kind, _actor), do: :everything
  def seen(%{owner_id: owner}, _kind, %{subject: owner}), do: :everything

  def seen(account, kind, _actor) do
    case Map.fetch!(account, kind) do
      "metadata" -> :metadata
      "subject" -> :subject
      _share_everything -> :everything
    end
  end
end
