defmodule CrmWeb.SavedDirectory do
  @moduledoc "Private directory preferences, checked against today's fields and member grants."
  alias Crm.DirectoryViews
  alias CrmWeb.{ContractCall, Directory}
  alias CrmWeb.DirectoryControls, as: Controls

  @spec read(map()) :: {:ok, map()} | {:unreadable, String.t()} | :invalid
  def read(a) do
    if authorized?(a), do: DirectoryViews.read(a.actor.subject, a.kind), else: :invalid
  end

  defp authorized?(a) do
    ContractCall.actor(a.session) == {:ok, a.actor} and permitted?(a.kind, a.actor)
  end

  defp permitted?(:company, actor),
    do:
      Crm.Authorizer.permits?(
        actor,
        Crm.Contracts.Companies,
        "company_id",
        ~w(crm.page_companies crm.list_companies crm.find_company)
      )

  defp permitted?(:person, actor),
    do:
      Crm.Authorizer.permits?(
        actor,
        Crm.Contracts.People,
        "person_id",
        ~w(crm.page_people crm.list_people crm.find_person)
      )

  @spec menu(map()) :: map()
  def menu(data),
    do: %{
      revision: data.revision,
      selected: data.selected,
      names: Map.new(data.views, fn {id, v} -> {id, v["name"]} end)
    }

  @spec resolve(map(), map(), map()) :: {:ok, struct()} | :invalid | :repair
  def resolve(a, %{selected: id} = data, params)
      when is_binary(id) and not is_map_key(params, "view") and not is_map_key(params, "trash") do
    restore(a, data, id, false)
  end

  def resolve(a, data, params) do
    with {:ok, c} <- Directory.resolve(a.session, a.actor, a.kind, params),
         true <- is_nil(c.revision) or c.revision == data.revision do
      {:ok, c}
    else
      _ -> :invalid
    end
  end

  @spec current?(map()) :: boolean()
  def current?(a),
    do: authorized?(a) and DirectoryViews.current?(a.actor.subject, a.kind, a.saved.revision)

  @spec change(map(), String.t(), map()) :: :ok | :invalid | :repair | :calendar_unavailable
  def change(a, action, attrs) do
    with {:ok, data} <- read(a),
         true <- data.revision == a.saved.revision,
         {:ok, next} <- edit(a, data, action, attrs),
         true <- authorized?(a) do
      if next == data, do: :ok, else: DirectoryViews.write(a.actor.subject, a.kind, next)
    else
      :calendar_unavailable -> :calendar_unavailable
      :repair -> :repair
      _ -> :invalid
    end
  end

  defp edit(a, data, "save", %{"name" => name})
       when is_binary(name) and not a.paused and a.panel in ["new", "update"] do
    name = String.trim(name)
    id = if a.panel == "new", do: Ecto.UUID.generate(), else: data.selected

    with true <- is_binary(id) and byte_size(name) in 1..160 and not String.contains?(name, <<0>>),
         {:ok, _} <- check_page(a, a.controls) do
      put(data, id, name, a.controls)
    end
  end

  defp edit(a, data, "open", %{"id" => id}) when is_binary(id) do
    with {:ok, c} <- restore(a, data, id, false),
         {:ok, _} <- check_page(a, c) do
      {:ok, %{data | selected: id}}
    end
  end

  defp edit(a, data, "confirm", _) when is_binary(a.repair) do
    id = a.repair

    with {:ok, c} <- restore(a, data, id, true),
         {:ok, _} <- check_page(a, c) do
      put(data, id, data.views[id]["name"], c)
    end
  end

  defp edit(a, data, "delete-confirm", _) when a.panel == "delete" and is_binary(data.selected) do
    {:ok, %{data | views: Map.delete(data.views, data.selected), selected: nil}}
  end

  defp edit(_, data, "all", _), do: {:ok, %{data | selected: nil}}
  defp edit(_, _, _, _), do: :invalid

  defp check_page(a, c) do
    case Directory.load(a.session, a.actor, c) do
      :invalid when c.layout == "calendar" -> :calendar_unavailable
      result -> result
    end
  end

  defp put(data, id, name, c) do
    definition = %{
      "version" => 1,
      "layout" => "table",
      "columns" => c.columns,
      "sort" => c.sort,
      "dir" => c.dir,
      "trash" => c.trash,
      "company" => c.company,
      "filter" => encode(c.filter)
    }

    definition =
      case c.layout do
        "table" ->
          definition

        "board" ->
          Map.merge(definition, %{"version" => 2, "layout" => "board", "grouping" => c.grouping})

        "calendar" ->
          Map.merge(definition, %{
            "version" => 3,
            "layout" => "calendar",
            "date_field" => c.date_field
          })
      end

    view = %{"name" => name, "definition" => definition}
    {:ok, %{data | views: Map.put(data.views, id, view), selected: id}}
  end

  defp encode(nil), do: nil

  defp encode(%{join: join, children: children}),
    do: %{"join" => join, "children" => Enum.map(children, &encode/1)}

  defp encode(n),
    do: %{
      "field" => n.field,
      "type" => to_string(Controls.type(n.field)),
      "op" => n.op,
      "value" => n.value,
      "currency" => if(n.field == "annual_revenue", do: n.currency, else: "")
    }

  defp restore(a, data, id, repair) do
    opts = Directory.options(a.kind, a.actor)

    with %{"definition" => d} <- data.views[id],
         {:ok, c} <- decode(d, a.kind),
         c = %{c | revision: data.revision},
         corrected = repair(c, opts),
         true <- repair or corrected == c,
         {:ok, _} <- Controls.query(corrected, opts) do
      {:ok, corrected}
    else
      false -> :repair
      _ -> :invalid
    end
  end

  defp decode(%{"version" => 3, "layout" => "calendar", "date_field" => field} = d, kind)
       when map_size(d) == 9 and is_binary(field) and byte_size(field) in 1..64 do
    table = Map.delete(%{d | "version" => 1, "layout" => "table"}, "date_field")

    with {:ok, c} <- decode(table, kind) do
      {:ok,
       %{
         c
         | layout: "calendar",
           date_field: field,
           month: Date.beginning_of_month(Date.utc_today())
       }}
    end
  end

  defp decode(%{"version" => 2, "layout" => "board", "grouping" => field} = d, kind)
       when map_size(d) == 9 and is_binary(field) do
    table = Map.delete(%{d | "version" => 1, "layout" => "table"}, "grouping")

    with {:ok, c} <- decode(table, kind) do
      {:ok, %{c | layout: "board", grouping: field}}
    end
  end

  defp decode(
         %{
           "version" => 1,
           "layout" => "table",
           "columns" => cols,
           "sort" => sort,
           "dir" => dir,
           "trash" => trash,
           "company" => company,
           "filter" => tree
         } = d,
         kind
       )
       when map_size(d) == 8 and is_list(cols) and is_binary(sort) and dir in ["asc", "desc"] and
              is_boolean(trash) and (is_nil(company) or (kind == :person and is_binary(company))) do
    with true <- "name" in cols and Enum.uniq(cols) == cols and Enum.all?(cols, &is_binary/1),
         true <- is_nil(tree) or (is_map(tree) and is_map_key(tree, "join")),
         {:ok, filter} <- filter(tree),
         true <- length(Controls.nodes(filter)) <= 64 do
      {:ok,
       %Controls{
         kind: kind,
         columns: cols,
         sort: sort,
         dir: dir,
         trash: trash,
         company: company,
         filter: filter
       }}
    else
      _ -> :invalid
    end
  end

  defp decode(_, _), do: :invalid
  defp filter(nil), do: {:ok, nil}
  defp filter(tree), do: node_from(tree, 1)

  defp node_from(%{"join" => join, "children" => children} = n, depth)
       when map_size(n) == 2 and join in ["and", "or"] and is_list(children) and
              length(children) in 1..64 and depth <= 5 do
    nodes = Enum.map(children, &node_from(&1, depth + 1))

    if :invalid in nodes,
      do: :invalid,
      else:
        {:ok, %{id: Ecto.UUID.generate(), join: join, children: Enum.map(nodes, &elem(&1, 1))}}
  end

  defp node_from(
         %{"field" => field, "type" => type, "op" => op, "value" => v, "currency" => cur} = n,
         _
       )
       when map_size(n) == 5 and is_binary(field) and is_binary(op) and byte_size(v) <= 256 and
              byte_size(cur) <= 256 do
    current = Controls.type(field)

    if (current == :removed or type == to_string(current)) and op in Controls.operators_for(type) and
         (op != "unknown" or (v == "" and cur == "")) and
         (type == "money" or cur == ""),
       do: {:ok, %{id: Ecto.UUID.generate(), field: field, op: op, value: v, currency: cur}},
       else: :invalid
  end

  defp node_from(_, _), do: :invalid

  defp repair(c, opts) do
    c =
      if Controls.layout_allowed?(c, opts),
        do: c,
        else: %{c | layout: "table", grouping: nil, date_field: nil, month: nil}

    %{
      c
      | columns: Enum.filter(c.columns, &(&1 in opts.columns)),
        sort: if(c.sort in opts.sorts, do: c.sort, else: hd(opts.sorts)),
        company: if(opts.picker, do: c.company),
        filter: prune(c.filter, opts)
    }
  end

  defp prune(nil, _), do: nil

  defp prune(%{children: children} = n, opts) do
    kept = Enum.map(children, &prune(&1, opts)) |> Enum.reject(&is_nil/1)
    if kept != [], do: %{n | children: kept}
  end

  defp prune(%{field: "industry_id", op: "eq"} = n, opts) do
    if Enum.any?(Map.get(opts, :industries, []), &(elem(&1, 1) == n.value)), do: n
  end

  defp prune(n, opts), do: if(n.field in opts.fields, do: n)
end
