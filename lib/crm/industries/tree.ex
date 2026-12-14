defmodule Crm.Industries.Tree do
  @moduledoc "The directory hierarchy and its versioned changes."
  use Crm.Contracts.Industries, aggregate: :industry_tree
  alias Crm.Domain.Values.IndustryNode

  @impl true
  def add_industry(c, s) do
    with :ok <- current(c, s),
         :ok <- valid_name(c.name),
         :ok <- parent(c, s),
         :ok <- unique(s, c.name, c.parent_id, nil),
         :ok <- fits(s, c.parent_id, 1) do
      if length(s.industries) >= 1000 do
        reject(:bounded_industry_count)
      else
        emit(%IndustryAdded{
          tree_id: c.tree_id,
          version: s.version + 1,
          industry_id: c.industry_id,
          name: String.trim(c.name),
          parent_id: c.parent_id
        })
      end
    end
  end

  @impl true
  def rename_industry(c, s) do
    with :ok <- current(c, s),
         {:ok, node} <- active(c, s),
         :ok <- valid_name(c.name),
         :ok <- unique(s, c.name, node.parent_id, node.industry_id) do
      emit(%IndustryRenamed{
        tree_id: c.tree_id,
        version: s.version + 1,
        industry_id: c.industry_id,
        name: String.trim(c.name)
      })
    end
  end

  @impl true
  def move_industry(c, s) do
    with :ok <- current(c, s),
         {:ok, node} <- active(c, s),
         :ok <- parent(c, s),
         branch = subtree(s.industries, node),
         :ok <- acyclic(branch, c.parent_id),
         :ok <- unique(s, node.name, c.parent_id, node.industry_id),
         :ok <- fits(s, c.parent_id, Enum.max_by(branch, &elem(&1, 1)) |> elem(1)) do
      emit(%IndustryMoved{
        tree_id: c.tree_id,
        version: s.version + 1,
        industry_id: c.industry_id,
        parent_id: c.parent_id
      })
    end
  end

  @impl true
  def archive_industry(c, s) do
    with :ok <- current(c, s), {:ok, node} <- active(c, s) do
      ids = for {n, _} <- subtree(s.industries, node), not n.archived, do: n.industry_id

      emit(%IndustryArchived{
        tree_id: c.tree_id,
        version: s.version + 1,
        industry_id: c.industry_id,
        affected_ids: ids
      })
    end
  end

  @impl true
  def restore_industry(c, s) do
    with :ok <- current(c, s),
         %{archived: true} = node <- find(s, c.industry_id),
         :ok <- parent(node, s) do
      emit(%IndustryRestored{
        tree_id: c.tree_id,
        version: s.version + 1,
        industry_id: c.industry_id
      })
    else
      nil -> reject(:archived_industry)
      %{archived: false} -> reject(:archived_industry)
      refusal -> refusal
    end
  end

  defp current(%{tree_id: tree}, _) when tree != "directory", do: reject(:canonical_industry_tree)
  defp current(%{expected_version: v}, %{version: v}), do: :ok
  defp current(_, _), do: reject(:current_tree_version)
  defp find(s, id), do: Enum.find(s.industries, &(&1.industry_id == id))

  defp active(c, s) do
    case find(s, c.industry_id) do
      %{archived: false} = node -> {:ok, node}
      _ -> reject(:active_industry)
    end
  end

  defp parent(%{parent_id: nil}, _), do: :ok

  defp parent(c, s) do
    if match?(%{archived: false}, find(s, c.parent_id)),
      do: :ok,
      else: reject(:active_industry_parent)
  end

  defp valid_name(name) do
    if String.length(String.trim(name)) in 1..100, do: :ok, else: reject(:valid_industry_name)
  end

  defp unique(s, name, parent, except) do
    key = normalize(name)

    if Enum.any?(
         s.industries,
         &(&1.parent_id == parent and &1.industry_id != except and normalize(&1.name) == key)
       ), do: reject(:unique_sibling_name), else: :ok
  end

  defp normalize(name), do: name |> String.trim() |> String.normalize(:nfc) |> String.downcase()

  defp acyclic(branch, id) do
    if Enum.any?(branch, fn {node, _} -> node.industry_id == id end),
      do: reject(:acyclic_industry_tree),
      else: :ok
  end

  defp fits(_, _, height) when height > 8, do: reject(:bounded_industry_depth)
  defp fits(_, nil, _), do: :ok
  defp fits(s, id, height), do: fits(s, find(s, id).parent_id, height + 1)

  def subtree(nodes, node), do: walk(Enum.group_by(nodes, & &1.parent_id), node, 1)

  defp walk(children, node, depth) do
    [
      {node, depth}
      | Enum.flat_map(Map.get(children, node.industry_id, []), &walk(children, &1, depth + 1))
    ]
  end

  @impl true
  def evolve(s, e), do: %{s | version: e.version, industries: apply_change(s.industries, e)}

  defp apply_change(nodes, %IndustryAdded{} = e),
    do: [
      %IndustryNode{
        industry_id: e.industry_id,
        parent_id: e.parent_id,
        name: e.name,
        archived: false
      }
      | nodes
    ]

  defp apply_change(nodes, %IndustryRenamed{} = e), do: update(nodes, e, &%{&1 | name: e.name})

  defp apply_change(nodes, %IndustryMoved{} = e),
    do: update(nodes, e, &%{&1 | parent_id: e.parent_id})

  defp apply_change(nodes, %IndustryRestored{} = e),
    do: update(nodes, e, &%{&1 | archived: false})

  defp apply_change(nodes, %IndustryArchived{} = e) do
    ids = MapSet.new(e.affected_ids)

    Enum.map(nodes, fn n ->
      if MapSet.member?(ids, n.industry_id), do: %{n | archived: true}, else: n
    end)
  end

  defp update(nodes, e, fun),
    do: Enum.map(nodes, fn n -> if n.industry_id == e.industry_id, do: fun.(n), else: n end)
end
