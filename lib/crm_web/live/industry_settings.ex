defmodule CrmWeb.Live.IndustrySettings do
  @moduledoc "The authorized directory snapshot and changes a Settings form may submit."
  alias CrmWeb.ContractCall, as: Call
  @actions ~w(add rename move archive restore)

  @spec load(map()) :: map() | nil
  def load(session) do
    with {:ok, actor} <- Call.actor(session),
         {:ok, tree} <- Call.query(actor, "crm.get_industry_tree") do
      nodes = Map.new(tree.industries, &{&1.industry_id, &1})

      options =
        tree.industries
        |> Enum.reject(& &1.archived)
        |> Enum.map(&{path(nodes, &1), &1.industry_id})
        |> Enum.sort()

      grants = Enum.filter(@actions, &Crm.Authorizer.direct?(actor, "crm.#{&1}_industry"))

      %{
        actor: actor,
        version: tree.version,
        nodes: nodes,
        industries: tree.industries,
        options: options,
        grants: grants
      }
    else
      _ -> nil
    end
  end

  @spec path(map(), struct()) :: String.t()
  def path(_, %{parent_id: nil, name: name}), do: name
  def path(nodes, node), do: path(nodes, Map.fetch!(nodes, node.parent_id)) <> " / " <> node.name

  @spec submit(map(), map(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def submit(session, %{state: state, mode: op, selected: id, key: key}, attrs) do
    with {:ok, actor} when actor == state.actor <- Call.actor(session),
         true <- op in state.grants and attrs["key"] == key,
         {:ok, %{version: v}} when v == state.version <-
           Call.query(actor, "crm.get_industry_tree"),
         {:ok, fields} <- fields(op, id, attrs),
         params = Map.merge(fields, %{tree_id: "directory", expected_version: v}),
         {:ok, %{events: [event]}} <- Call.command(actor, "crm.#{op}_industry", params, key),
         true <- event.version == v + 1 and (op == "add" or event.industry_id == id) do
      {:ok, event.industry_id}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      _ -> {:error, "The tree or your access changed. Review the latest version and try again."}
    end
  end

  defp fields("add", id, %{"name" => name}) when is_binary(name),
    do: {:ok, %{name: name, parent_id: id}}

  defp fields("rename", id, %{"name" => name}) when is_binary(name),
    do: {:ok, %{industry_id: id, name: name}}

  defp fields("move", id, %{"parent" => parent}) when is_binary(parent),
    do: {:ok, %{industry_id: id, parent_id: if(parent != "", do: parent)}}

  defp fields(op, id, _) when op in ["archive", "restore"], do: {:ok, %{industry_id: id}}
  defp fields(_, _, _), do: {:error, "Check the form and try again."}
end
