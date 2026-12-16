defmodule CrmWeb.DirectoryControls do
  @moduledoc "The editable filter tree and display choices for a directory page."
  alias Crm.DirectoryPage
  alias CrmWeb.Live.Records

  @derive {Inspect, only: [:kind, :page]}
  defstruct [
    :kind,
    :revision,
    :workspace,
    :shared_baseline,
    :traversal,
    :columns,
    :filter,
    :company,
    :grouping,
    :date_field,
    :month,
    layout: "table",
    sort: "name",
    dir: "asc",
    q: "",
    trash: false,
    page: 1
  ]

  @type t :: %__MODULE__{}
  @labels %{
    "icp" => "ICP",
    "employee_count" => "Employees",
    "industry_id" => "Industry",
    "domain" => "Domain",
    "owner" => "Account owner",
    "added" => "Added",
    "changed" => "Changed",
    "name" => "Name",
    "revenue" => "Annual revenue",
    "job" => "Job title",
    "company" => "Company",
    "email" => "Email",
    "surname" => "Surname",
    "job_title" => "Job title",
    "domain_name" => "Domain",
    "annual_revenue" => "Annual revenue",
    "company_id" => "Company ID",
    "account_owner_id" => "Owner ID",
    "contains" => "contains",
    "eq" => "is",
    "unknown" => "is unknown",
    "gt" => ">",
    "gte" => "≥",
    "lt" => "<",
    "lte" => "≤"
  }

  @spec label(String.t()) :: String.t()
  def label("custom:" <> id), do: "Custom field " <> String.slice(id, 0, 8)
  def label(key), do: Map.fetch!(@labels, key)

  @spec options(atom(), boolean()) :: map()
  defdelegate options(kind, picker), to: Crm.DirectoryFields

  @spec default(atom(), map()) :: t()
  def default(kind, options),
    do: %__MODULE__{kind: kind, columns: options.columns, sort: hd(options.sorts)}

  @spec operators(String.t()) :: [String.t()]
  def operators(field), do: operators_for(to_string(type(field)))

  @spec operators_for(String.t()) :: [String.t()]
  def operators_for("count"), do: ~w(eq gt gte lt lte unknown)
  def operators_for(t) when t in ["boolean", "choice"], do: ~w(eq unknown)
  def operators_for("money"), do: ~w(eq gt gte lt lte unknown)
  def operators_for("text"), do: ~w(contains eq unknown)
  def operators_for("identifier"), do: ~w(eq unknown)
  def operators_for(_), do: []

  @spec group(map()) :: map()
  def group(opts), do: %{id: id(), join: "and", children: [leaf(hd(opts.fields))]}
  defp id, do: Integer.to_string(System.unique_integer([:positive]))

  defp leaf(field),
    do: %{id: id(), field: field, op: hd(operators(field)), value: "", currency: ""}

  @spec nodes(map() | nil) :: [map()]
  def nodes(nil), do: []
  def nodes(%{children: children} = node), do: [node | Enum.flat_map(children, &nodes/1)]
  def nodes(node), do: [node]

  @spec edit(map(), String.t(), String.t(), map()) :: map() | nil
  def edit(%{id: id}, id, "remove", _), do: nil

  def edit(%{id: id, children: children} = node, id, action, opts) do
    child = if action == "group", do: group(opts), else: leaf(hd(opts.fields))
    %{node | children: List.insert_at(children, -1, child)}
  end

  def edit(%{children: children} = node, id, action, opts) do
    case Enum.map(children, &edit(&1, id, action, opts)) |> Enum.reject(&is_nil/1) do
      [] -> nil
      rest -> %{node | children: rest}
    end
  end

  def edit(node, _, _, _), do: node

  @spec update(map(), map(), map()) :: {:ok, map()} | :invalid
  def update(tree, params, opts) when is_map(params) do
    all = nodes(tree)

    if map_size(params) == length(all) and Enum.all?(all, &valid_input?(&1, params[&1.id], opts)),
      do: {:ok, merge(tree, params)},
      else: :invalid
  end

  def update(_, _, _), do: :invalid

  defp valid_input?(%{join: _}, %{"join" => join} = attrs, _),
    do: map_size(attrs) == 1 and join in ~w(and or)

  defp valid_input?(node, %{"field" => field, "op" => op} = attrs, opts) do
    Map.has_key?(node, :field) and field in opts.fields and
      (field != node.field or op in operators(field)) and
      Enum.all?(attrs, fn {k, v} ->
        k in ~w(field op value currency) and is_binary(v) and byte_size(v) <= 256
      end)
  end

  defp valid_input?(_, _, _), do: false

  defp merge(%{children: children} = group, params),
    do: %{
      group
      | join: params[group.id]["join"],
        children: Enum.map(children, &merge(&1, params))
    }

  defp merge(node, params) do
    attrs = params[node.id]

    cond do
      node.field != attrs["field"] ->
        %{leaf(attrs["field"]) | id: node.id}

      attrs["op"] == "unknown" ->
        %{node | op: "unknown", value: "", currency: ""}

      true ->
        %{node | op: attrs["op"], value: attrs["value"] || "", currency: attrs["currency"] || ""}
    end
  end

  @spec shared_fields(t()) :: tuple()
  def shared_fields(c), do: {c.columns, c.sort, c.dir, encode(c.filter, c.company), c.q, c.trash}

  @spec changed?(t()) :: boolean()
  def changed?(%{workspace: nil}), do: true
  def changed?(c), do: shared_fields(c) != c.shared_baseline

  @spec query(t(), map()) :: {:ok, map()} | :invalid
  def query(c, opts) do
    catalogue = %{c.kind => Map.new(opts.fields, &{&1, filter_type(&1, opts)})}

    params = %{
      page: c.page,
      page_size: 25,
      sort: c.sort,
      dir: c.dir,
      q: Records.blank(c.q),
      in_trash: c.trash,
      filter: encode(c.filter, c.company)
    }

    with true <- layout_allowed?(c, opts),
         true <- c.sort in opts.sorts and c.dir in ~w(asc desc),
         true <- "name" in c.columns and Enum.all?(c.columns, &(&1 in opts.columns)),
         true <- is_nil(c.company) or opts.picker,
         {:ok, _} <- DirectoryPage.prepare(params, c.kind, catalogue) do
      {:ok, params}
    else
      _ -> :invalid
    end
  end

  @spec layout_allowed?(t(), map()) :: boolean()
  def layout_allowed?(%{layout: "table", grouping: nil, date_field: nil, month: nil}, _), do: true

  def layout_allowed?(%{layout: "board", grouping: field, date_field: nil, month: nil}, %{
        grouping: field
      })
      when is_binary(field), do: true

  def layout_allowed?(
        %{layout: "calendar", grouping: nil, date_field: field, month: %Date{day: 1, year: year}},
        _
      )
      when field in ~w(added changed) and year in 1..9999, do: true

  def layout_allowed?(_, _), do: false

  defp filter_type("industry_id", opts), do: {:choice, Enum.map(opts.industries, &elem(&1, 1))}
  defp filter_type(field, _), do: type(field)
  @spec type(String.t()) :: atom()
  def type("icp"), do: :boolean
  def type("employee_count"), do: :count
  def type("industry_id"), do: :choice
  def type("annual_revenue"), do: :money
  def type(key) when key in ~w(company_id account_owner_id), do: :identifier
  def type(key) when key in ~w(name domain_name job_title), do: :text
  def type(_), do: :removed

  defp encode(nil, nil), do: nil
  defp encode(tree, nil), do: Jason.encode!(predicate(tree))

  defp encode(tree, company) do
    match = %{field: "company_id", op: "eq", value: company}
    Jason.encode!(if tree, do: %{and: [match, predicate(tree)]}, else: match)
  end

  defp predicate(%{join: join, children: children}),
    do: %{join => Enum.map(children, &predicate/1)}

  defp predicate(%{op: "unknown", field: field}), do: %{field: field, op: "unknown"}
  defp predicate(node), do: %{field: node.field, op: node.op, value: operand(node)}

  defp operand(%{field: "annual_revenue", value: value, currency: currency}) do
    if Regex.match?(~r/\A[0-9]{1,13}(?:\.[0-9]{1,6})?\z/, value) and
         Regex.match?(~r/\A[A-Za-z]{3}\z/, currency),
       do: Records.money(value, currency)
  end

  defp operand(%{field: "icp", value: value}), do: %{"true" => true, "false" => false}[value]

  defp operand(%{field: "employee_count", value: value}) do
    if Regex.match?(~r/\A[0-9]{1,19}\z/, value), do: String.to_integer(value)
  end

  defp operand(node), do: node.value
end
