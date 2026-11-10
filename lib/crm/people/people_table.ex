defmodule Crm.People.PeopleTable do
  @moduledoc """
  The read model `people`: one row per person, as Twenty's person table holds it, with the
  primary email beside it, in lower case, for the rule that two active people never share one
  (`Crm.Supplier`). Erasing a person blanks their details here.
  """

  use Crm.Contracts.People, read_model: :people

  import Ecto.Query

  alias Crm.People.Person
  alias Crm.ReadModels

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.People,
      read_model: :people,
      table: "people",
      key: :person_id,
      columns: &columns/1
    }

  @doc "A person's primary email, as two people are compared by, or nil."
  @spec primary_email(map() | nil) :: String.t() | nil
  def primary_email(%{primary_email: email}) when is_binary(email),
    do: email |> String.trim() |> String.downcase()

  def primary_email(_emails), do: nil

  defp columns(row),
    do: %{
      sort_name: sort_name(row.name),
      primary_email: primary_email(row.emails),
      company_id: row.company_id,
      deleted: row.deleted_at != nil
    }

  defp sort_name(%{} = name),
    do:
      [Map.get(name, :first_name), Map.get(name, :last_name)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> String.downcase()

  defp sort_name(_name), do: nil

  @impl true
  def added(%Added{} = event) do
    at = ReadModels.at(event)

    ReadModels.put(
      table(),
      ReadModels.take(event, [:person_id, :company_id | Person.details()])
      |> Map.merge(%{added_at: at, changed_at: at, deleted_at: nil})
    )
  end

  @impl true
  def details_changed(%DetailsChanged{} = event),
    do: change(event, ReadModels.take(event, Person.details()))

  @impl true
  def company_changed(%CompanyChanged{} = event),
    do: change(event, %{company_id: event.company_id})

  @impl true
  def deleted(%Deleted{} = event), do: change(event, %{deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, %{deleted_at: nil})

  @impl true
  def destroyed(%Destroyed{} = event), do: ReadModels.delete(table(), event.person_id)

  # A destroyed company's people work nowhere.
  @impl true
  def company_destroyed(event) do
    ReadModels.update_all(
      table(),
      from(r in "people", where: r.company_id == ^event.company_id),
      &%{&1 | company_id: nil}
    )
  end

  @impl true
  def forget(:person, id),
    do:
      ReadModels.update(
        table(),
        id,
        &Map.merge(&1, Map.new(Person.details(), fn f -> {f, nil} end))
      )

  @impl true
  def reset, do: ReadModels.reset(table())

  defp change(event, changes) do
    ReadModels.update(table(), event.person_id, fn row ->
      row |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end
