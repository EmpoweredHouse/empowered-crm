defmodule Crm.Dashboards.Lists do
  @moduledoc """
  The lists a widget may read: the queries that answer every record of an object, with the
  parameters each takes and the fields its rows may be grouped by, read from their contracts.
  A personal field groups nothing, so no widget lays a person's details out.
  """

  alias EhOsContract.Model

  @lists %{
    "crm.list_companies" => Crm.Contracts.Companies,
    "crm.list_people" => Crm.Contracts.People,
    "crm.list_opportunities" => Crm.Contracts.Opportunities,
    "crm.list_notes" => Crm.Contracts.Notes,
    "crm.list_tasks" => Crm.Contracts.Tasks
  }

  @doc "The lists, by their query's capability."
  @spec names() :: [String.t()]
  def names, do: @lists |> Map.keys() |> Enum.sort()

  @doc "The parameters the list `name` takes, by name."
  @spec params(String.t()) :: [String.t()]
  def params(name), do: for(p <- query(name).params, do: Atom.to_string(p.name))

  @doc "The fields the rows of the list `name` may be grouped by."
  @spec groupable(String.t()) :: [String.t()]
  def groupable(name) do
    model = Model.fetch(@lists[name])
    read_model = Enum.find(model.read_models, &(&1.name == query(name).reads))

    for field <- read_model.fields,
        field[:personal] == nil and field[:subject] == nil,
        groupable_type?(field.type),
        do: Atom.to_string(field.name)
  end

  defp groupable_type?(type) when type in [:string, :boolean, :id], do: true
  defp groupable_type?({:id, _object}), do: true
  defp groupable_type?(type) when is_atom(type), do: enum?(type)
  defp groupable_type?(_other), do: false

  defp enum?(type) do
    match?(%{type: {:enum, _}}, Map.get(EhOsContract.Codec.values(Crm.Domain), type))
  end

  @doc "Whether `widget` reads a list, with parameters it takes, grouped by a field it has."
  @spec valid?(map()) :: boolean()
  def valid?(widget) do
    name = widget.query

    Map.has_key?(@lists, name) and
      parameters_known?(name, Map.get(widget, :parameters)) and
      (Map.get(widget, :group_by) in [nil, ""] or widget.group_by in groupable(name))
  end

  @doc "A widget's parameters, decoded, or `:error` when they are no JSON object."
  @spec parameters(String.t() | nil) :: {:ok, map()} | :error
  def parameters(nil), do: {:ok, %{}}
  def parameters(""), do: {:ok, %{}}

  def parameters(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> {:ok, map}
      _other -> :error
    end
  end

  defp parameters_known?(name, json) do
    case parameters(json) do
      {:ok, map} -> Enum.all?(Map.keys(map), &(&1 in params(name)))
      :error -> false
    end
  end

  defp query(name) do
    "crm." <> query = name
    Enum.find(Model.fetch(@lists[name]).queries, &(Atom.to_string(&1.name) == query))
  end
end
