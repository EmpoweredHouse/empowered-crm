defmodule Crm.Import.Matching do
  @moduledoc """
  Which person a handle is: an active person whose primary email it is, or else one whose
  additional emails hold it, compared in lower case, as Twenty matches participants.
  """

  import Ecto.Query

  alias Crm.People.PeopleTable
  alias Crm.ReadModels

  @doc "The person of each handle that is someone's, by handle."
  @spec people([String.t()]) :: %{String.t() => String.t()}
  def people([]), do: %{}

  def people(handles) do
    handles = handles |> Enum.map(&String.downcase/1) |> Enum.uniq()

    primary =
      from(p in "people",
        where: not p.deleted and p.primary_email in ^handles,
        select: {p.primary_email, p.person_id}
      )
      |> ReadModels.repo().all()
      |> Map.new()

    case handles -- Map.keys(primary) do
      [] -> primary
      rest -> Map.merge(additional(rest), primary)
    end
  end

  # The additional emails are inside the row only, so the active people are read for them.
  defp additional(handles) do
    PeopleTable.table()
    |> ReadModels.rows(
      from(p in "people", where: not p.deleted, order_by: p.person_id),
      Crm.Contracts.People.ReadModels.People.Row
    )
    |> Enum.flat_map(fn person ->
      for email <- additional_emails(person),
          email = String.downcase(email),
          email in handles,
          do: {email, person.person_id}
    end)
    |> Enum.reverse()
    |> Map.new()
  end

  defp additional_emails(%{emails: %{additional_emails: emails}}) when is_list(emails), do: emails
  defp additional_emails(_person), do: []
end
