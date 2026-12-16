defmodule Crm.WorkspaceViews.Definition do
  @moduledoc "Canonical value-free definitions. Syntax is independent of the current viewer."
  alias Crm.{Authorizer, DirectoryFields}

  @company DirectoryFields.options(:company, true) |> DirectoryFields.qualify(:syntax)
  @person DirectoryFields.options(:person, true)
  @known Map.new([:fields, :columns, :sorts], &{&1, @company[&1] ++ @person[&1]})

  @spec directory?(struct(), atom()) :: boolean()
  def directory?(actor, :company),
    do:
      Authorizer.permits?(
        actor,
        Crm.Contracts.Companies,
        "company_id",
        ~w(crm.page_companies crm.list_companies crm.find_company)
      )

  def directory?(actor, :person),
    do:
      Authorizer.permits?(
        actor,
        Crm.Contracts.People,
        "person_id",
        ~w(crm.page_people crm.list_people crm.find_person)
      )

  def directory?(_, _), do: false

  @spec available?(struct(), atom() | nil, term()) :: boolean()
  def available?(actor, kind, json) do
    valid?(json, options(actor, kind))
  end

  @spec options(struct(), atom() | nil) :: map() | nil
  def options(actor, kind) do
    if directory?(actor, kind),
      do:
        DirectoryFields.options(kind, kind == :person and directory?(actor, :company))
        |> then(fn opts ->
          if kind == :company, do: DirectoryFields.qualify(opts, actor), else: opts
        end)
        |> Map.merge(%{actor: actor, kind: kind})
  end

  @spec safe?(term()) :: boolean()
  def safe?(json), do: valid?(json, @known)

  @spec valid?(term(), map() | nil) :: boolean()
  def valid?(_, nil), do: false

  def valid?(json, options) when is_binary(json) and byte_size(json) <= 4608 do
    with {:ok,
          %{
            "version" => 1,
            "columns" => columns,
            "sort" => sort,
            "dir" => dir,
            "filter" => filter
          } = data} <- Jason.decode(json),
         true <- map_size(data) == 5 and json == Jason.encode!(data),
         true <- is_list(columns) and "name" in columns and Enum.uniq(columns) == columns,
         true <-
           Enum.all?(columns, &column?(&1, options)) and sort in options.sorts and
             dir in ~w(asc desc) do
      is_nil(filter) or valid_filter?(filter, options.fields)
    else
      _ -> false
    end
  end

  def valid?(_, _), do: false

  defp column?("metric:" <> id, %{actor: actor, kind: :company}),
    do: Crm.Metrics.table?(actor, id)

  defp column?("metric:" <> id, @known), do: Crm.CustomFields.Rules.id?(id)

  defp column?("custom:" <> id, %{actor: actor, kind: kind}),
    do: Crm.CustomFields.active?(actor, kind, id)

  defp column?("custom:" <> id, @known), do: Crm.CustomFields.Rules.id?(id)
  defp column?(key, options), do: key in options.columns

  # Validate the complete tree, including node and depth limits. Every type
  # supports unknown and no other operator belongs in a shared definition.
  defp valid_filter?(filter, fields) do
    catalogue = %{company: Map.new(fields, &{&1, :text})}

    with true <- byte_size(Jason.encode!(filter)) <= 4096,
         {:ok, tree} <- Crm.DirectoryFilters.validate(:company, filter, catalogue) do
      unknown?(tree)
    else
      _ -> false
    end
  end

  defp unknown?({:leaf, _, _, "unknown", nil}), do: true
  defp unknown?({_, children}), do: Enum.all?(children, &unknown?/1)
  defp unknown?(_), do: false
end
