defmodule CrmWeb.WorkspaceDirectory do
  @moduledoc "Apply a current shared definition to personal display choices. Never copy a result."
  alias CrmWeb.{ContractCall, DirectoryControls, Endpoint}
  alias Crm.WorkspaceViews.Definition
  @salt "workspace view submission v1"
  @find "crm.find_workspace_view"
  @list "crm.list_workspace_views"

  @spec menu(map(), pos_integer()) :: map()
  def menu(a, page), do: menu(a, page, "start", Enum.map(a.custom_columns, & &1.field_id))

  defp menu(a, page, cursor, selected) do
    actor = a.actor

    rows =
      if ContractCall.can?(actor, @list),
        do: ContractCall.rows(a.session, @list, %{kind: a.kind, page: page, page_size: 10}),
        else: []

    targets = Crm.WorkspaceViews.targets(actor, a.kind, page)

    {field_cursor, metric_page} = cursors(cursor)

    metrics =
      if a.kind == :company and (can?(actor, "publish") or can?(actor, "revise")) and
           Crm.Metrics.permits?(actor, "crm.find_metric") and metric_page do
        ContractCall.rows(a.session, "crm.list_metrics", %{
          record_kind: :company,
          page: metric_page,
          page_size: 20
        })
      else
        []
      end

    fields =
      if field_cursor != nil and (can?(actor, "publish") or can?(actor, "revise")) and
           Crm.CustomFields.permits?(actor, "find_custom_field") and
           Crm.CustomFields.permits?(actor, "list_custom_fields") do
        ContractCall.rows(a.session, "crm.list_custom_fields", %{
          record_kind: a.kind,
          status: :active,
          cursor: field_cursor,
          limit: 21
        })
      else
        []
      end

    choices =
      Enum.take(fields, 20) ++
        for(m <- metrics, "table" in m.definition.surfaces, do: metric_choice(m))

    next_field = if length(fields) > 20, do: Enum.at(fields, 19).field_id
    next_metric = if length(metrics) == 20 and metric_page < 1_000_000, do: metric_page + 1

    pinned =
      for id <- selected -- Enum.map(choices, & &1.field_id) do
        field(a, id) || %{field_id: id, name: nil}
      end

    %{
      cursor: cursor,
      next_cursor: if(next_field || next_metric, do: "#{next_field}/#{next_metric}"),
      fields: choices,
      pinned: pinned,
      selected: selected,
      original: Enum.map(a.custom_columns, & &1.field_id),
      page: page,
      more: page < 1000 and (length(rows) == 10 or length(targets) == 10),
      views: Enum.map(rows, &Map.take(&1, [:workspace_view_id, :revision])),
      targets: targets,
      open: ContractCall.can?(actor, @find),
      publish: can?(actor, "publish"),
      revise: can?(actor, "revise"),
      withdraw: can?(actor, "withdraw")
    }
  end

  @spec field_page(map(), String.t()) :: map()
  def field_page(a, cursor), do: menu(a, a.shared.page, cursor, a.shared.selected)

  @spec view_page(map(), pos_integer()) :: map()
  def view_page(a, page), do: menu(a, page, a.shared.cursor, a.shared.selected)

  @spec recovered_menu(map(), map()) :: map()
  def recovered_menu(a, %{proposed: nil}), do: menu(a, 1)
  def recovered_menu(a, %{proposed: json}), do: menu(a, 1, "start", custom_ids(json))

  defp cursors("start"), do: {"start", 1}

  defp cursors(cursor) do
    [f, m] = String.split(cursor, "/")
    {if(f != "", do: f), if(m != "", do: String.to_integer(m))}
  end

  defp metric_choice(m),
    do: %{
      field_id: "metric:" <> m.metric_id,
      explanation: CrmWeb.ExplanationPanel.column(m),
      abv: m.definition.key == "abv" and m.definition.mode == :manual,
      name: m.definition.name,
      active_version: m.active_version
    }

  defp field(%{kind: :company} = a, "metric:" <> id) do
    with %{definition: %{record_kind: :company, surfaces: surfaces}} = m <-
           ContractCall.row(a.session, "crm.find_metric", %{metric_id: id}),
         true <- "table" in surfaces do
      metric_choice(m)
    else
      _ -> nil
    end
  end

  defp field(a, id) do
    case ContractCall.row(a.session, "crm.find_custom_field", %{field_id: id}) do
      %{status: :active, record_kind: kind} = row when kind == a.kind ->
        Map.take(row, [:name, :field_id, :constraints, :version])

      _ ->
        nil
    end
  end

  defp custom_ids(nil), do: []

  defp custom_ids(json) do
    Enum.flat_map(Jason.decode!(json)["columns"], fn
      "custom:" <> id -> [id]
      "metric:" <> _ = key -> [key]
      _ -> []
    end)
  end

  defp reference("metric:" <> _ = key), do: key
  defp reference(id), do: "custom:" <> id

  defp resolve_fields(a, ids) do
    rows = Enum.map(ids, &field(a, &1))
    if nil in rows, do: :invalid, else: {:ok, rows}
  end

  defp can?(actor, operation),
    do:
      Crm.Authorizer.permits?(
        actor,
        Crm.Contracts.WorkspaceDirectoryViews,
        "workspace_view_id",
        ["crm.#{operation}_workspace_view"],
        :command
      )

  @spec current?(map(), struct()) :: boolean()
  def current?(_, %{workspace: nil}), do: true

  def current?(a, %{workspace: %{workspace_view_id: id, revision: rev}}) do
    match?(%{revision: ^rev}, find(a, id))
  end

  defp find(a, id) do
    with {:ok, actor} when actor == a.actor <- ContractCall.actor(a.session),
         {:ok, %{kind: kind} = row} when kind == a.kind <-
           ContractCall.query(actor, @find, %{workspace_view_id: id}) do
      row
    else
      _ -> nil
    end
  end

  @spec open(map(), String.t(), String.t()) :: {:ok, struct()} | :invalid
  def open(a, id, revision) do
    with %{definition: json} = row <- find(a, id),
         true <- to_string(row.revision) == revision,
         {:ok, d} <- Jason.decode(json) do
      c = a.controls

      filter =
        case d["filter"] do
          %{"field" => _} = leaf -> filter_node(%{"and" => [leaf]})
          tree -> filter_node(tree)
        end

      opened = %DirectoryControls{
        kind: a.kind,
        workspace: Map.take(row, [:workspace_view_id, :revision]),
        layout: c.layout,
        grouping: c.grouping,
        date_field: c.date_field,
        month: c.month,
        columns: Enum.reject(d["columns"], &String.starts_with?(&1, ["custom:", "metric:"])),
        sort: d["sort"],
        dir: d["dir"],
        filter: filter
      }

      {:ok, %{opened | shared_baseline: DirectoryControls.shared_fields(opened)}}
    else
      _ -> :invalid
    end
  end

  @spec columns(map(), struct()) :: {:ok, list()} | :invalid
  def columns(_, %{workspace: nil}), do: {:ok, []}

  def columns(a, %{workspace: %{workspace_view_id: id, revision: revision}}) do
    with %{definition: json, revision: ^revision} <- find(a, id) do
      resolve_fields(a, custom_ids(json))
    else
      _ -> :invalid
    end
  end

  defp filter_node(nil), do: nil

  defp filter_node(%{"field" => field}),
    do: %{id: Ecto.UUID.generate(), field: field, op: "unknown", value: "", currency: ""}

  defp filter_node(group) do
    [{join, children}] = Map.to_list(group)
    %{id: Ecto.UUID.generate(), join: join, children: Enum.map(children, &filter_node/1)}
  end

  @spec prepare(map(), String.t(), map()) :: {:ok, map()} | :invalid
  def prepare(%{shared: %{}} = a, op, params) when op in ~w(publish revise withdraw) do
    with {:ok, actor} when actor == a.actor <- ContractCall.actor(a.session),
         true <- can?(actor, op),
         true <-
           op == "withdraw" or DirectoryControls.changed?(a.controls) or
             a.shared.selected != a.shared.original,
         {:ok, input} <- input(a, op, params) do
      state = %{
        subject: actor.subject,
        kind: a.kind,
        operation: op,
        input: input,
        key: Ecto.UUID.generate()
      }

      with {:ok, review} <- review(a, state, nil) do
        bound = Map.put(state, :display, display(review))
        {:ok, %{review | token: Phoenix.Token.encrypt(Endpoint, @salt, bound, max_age: 1800)}}
      end
    else
      _ -> :invalid
    end
  end

  def prepare(_, _, _), do: :invalid

  defp input(a, "publish", _) do
    with {:ok, json} <- encode(a), do: {:ok, %{kind: a.kind, definition: json}}
  end

  defp input(a, op, %{"id" => id, "revision" => revision}) do
    with %{revision: rev} <- Enum.find(a.shared.targets, &(&1.workspace_view_id == id)),
         true <- to_string(rev) == revision,
         true <-
           is_nil(a.controls.workspace) or
             a.controls.workspace == %{workspace_view_id: id, revision: rev} do
      params = %{workspace_view_id: id, expected_revision: rev}

      if op == "withdraw" do
        {:ok, params}
      else
        with {:ok, json} <- encode(a), do: {:ok, Map.put(params, :definition, json)}
      end
    else
      _ -> :invalid
    end
  end

  defp input(_, _, _), do: :invalid

  # Never persist labels in the browser. Reconfirm if a definition changed during reconnect.
  defp display(review),
    do:
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary({review.labels, review.versions}, [:deterministic])
      )

  defp review(a, state, token) do
    with {:ok, review} <- resolve_review(a, state, token),
         true <- is_nil(token) or state[:display] == display(review) do
      {:ok, review}
    else
      _ -> :invalid
    end
  end

  defp resolve_review(a, state, token) do
    proposed = Map.get(state.input, :definition)

    with {:ok, target, definition} <- target(a, state),
         ids = Enum.uniq(custom_ids(definition) ++ custom_ids(proposed)),
         {:ok, fields} <- resolve_fields(a, ids) do
      {:ok,
       %{
         operation: state.operation,
         token: token,
         target: target,
         definition: definition,
         versions: Map.new(fields, &{&1.field_id, Map.get(&1, :active_version)}),
         labels: Map.new(fields, &{&1.field_id, &1.name}),
         proposed: proposed
       }}
    end
  end

  defp target(_, %{operation: "publish"}), do: {:ok, nil, nil}

  defp target(a, %{input: %{workspace_view_id: id, expected_revision: rev} = input}) do
    if Crm.WorkspaceViews.target?(a.actor, a.kind, input) do
      describe(find(a, id), %{workspace_view_id: id, revision: rev})
    else
      :invalid
    end
  end

  defp describe(nil, target), do: {:ok, target, nil}

  defp describe(%{revision: rev, definition: json}, %{revision: rev} = target),
    do: {:ok, target, json}

  defp describe(_, _), do: :invalid

  defp encode(
         %{controls: %{q: "", company: nil, trash: false} = c, draft: nil, paused: false} = a
       ) do
    with {:ok, params} <- DirectoryControls.query(c, a.opts),
         json =
           Jason.encode!(%{
             "version" => 1,
             "columns" => c.columns ++ Enum.map(a.shared.selected, &reference/1),
             "filter" => params.filter && Jason.decode!(params.filter),
             "sort" => c.sort,
             "dir" => c.dir
           }),
         true <- Definition.available?(a.actor, a.kind, json) do
      {:ok, json}
    else
      _ -> :invalid
    end
  end

  defp encode(_), do: :invalid

  @spec recover(map(), String.t()) :: {:ok, map()} | :invalid
  def recover(a, token) do
    with {:ok, state} <- decode(a, token), do: review(a, state, token)
  end

  defp decode(a, token) when is_binary(token) do
    with {:ok, actor} when actor == a.actor <- ContractCall.actor(a.session),
         {:ok, state} <- Phoenix.Token.decrypt(Endpoint, @salt, token, max_age: 1800),
         true <-
           state.subject == actor.subject and state.kind == a.kind and
             can?(actor, state.operation),
         true <-
           state.operation == "withdraw" or
             (Crm.DirectoryViews.active?(actor.subject) and
                Definition.available?(actor, a.kind, state.input.definition)) do
      {:ok, state}
    else
      _ -> :invalid
    end
  end

  defp decode(_, _), do: :invalid

  @spec submit(map(), String.t()) :: {:ok, String.t(), String.t()} | :withdrawn | :invalid
  def submit(a, token) do
    with {:ok, state} <- decode(a, token),
         {:ok, review} <- review(a, state, token),
         true <- review == a.submission,
         name = "crm.#{state.operation}_workspace_view",
         {:ok, receipt} <- ContractCall.command(a.actor, name, state.input, state.key),
         [event] <- receipt.events,
         true <-
           event.author_id == state.subject and event.kind == state.kind and
             event.revision == Map.get(state.input, :expected_revision, 0) + 1,
         true <-
           event.workspace_view_id ==
             Map.get(state.input, :workspace_view_id, event.workspace_view_id),
         true <- state.operation == "withdraw" or event.definition == state.input.definition,
         {:ok, actor} when actor == a.actor <- ContractCall.actor(a.session) do
      confirmed(a, state, event)
    else
      _ -> :invalid
    end
  end

  defp confirmed(a, %{operation: "withdraw"}, event) do
    if is_nil(find(a, event.workspace_view_id)), do: :withdrawn, else: :invalid
  end

  defp confirmed(a, _, event) do
    case find(a, event.workspace_view_id) do
      %{revision: rev, definition: json, author_id: owner}
      when rev == event.revision and json == event.definition and owner == event.author_id ->
        {:ok, event.workspace_view_id, to_string(rev)}

      _ ->
        :invalid
    end
  end
end
