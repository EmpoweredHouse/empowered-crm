defmodule CrmWeb.TaskPreview do
  @moduledoc "The verified task page and an independently selected, read-only task on one snapshot."

  alias CrmWeb.Live.{LinkTargets, Records}
  alias CrmWeb.RecordQuery

  @spec load(EhosContract.Actor.t(), map(), String.t() | nil) :: {map() | nil, map() | nil}
  def load(actor, query, id) do
    Crm.ReadModels.consistent(fn ->
      case read(actor, "crm.page_tasks", query) do
        %{items: _} = page -> {page, selected(actor, page, id)}
        _ -> {nil, nil}
      end
    end)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {nil, nil}
  catch
    :exit, _ -> {nil, nil}
  end

  defp selected(_, _, nil), do: nil

  # PageAccess withholds the entire selection on unverifiable links, even outside
  # the filter. Anonymous restricted rows cannot prove which off-page ID is safe.
  defp selected(actor, page, id) do
    with true <- page.restricted_count == 0 or Enum.any?(page.items, &(&1.task_id == id)),
         %{task_id: ^id, deleted_at: nil} = task <- read(actor, "crm.find_task", %{task_id: id}) do
      %{
        task: task,
        targets: task |> LinkTargets.of() |> Enum.uniq() |> Enum.map(&target(actor, &1)),
        history: read(actor, "crm.timeline", %{record_id: id})
      }
    else
      _ -> nil
    end
  end

  defp target(actor, key) do
    {kind, field, id} = identity(key)

    case read(actor, "crm.find_" <> kind, %{field => id}) do
      %{^field => ^id, deleted_at: nil} = row -> {LinkTargets.path(key), name(kind, row)}
      _ -> nil
    end
  end

  defp identity("company:" <> id), do: {"company", :company_id, id}
  defp identity("person:" <> id), do: {"person", :person_id, id}
  defp identity("opportunity:" <> id), do: {"opportunity", :opportunity_id, id}

  defp name("person", row), do: Records.person_name(row)
  defp name("company", row), do: Records.name(row.name, "Unnamed company")
  defp name("opportunity", row), do: Records.name(row.name, "Unnamed opportunity")

  defp read(actor, name, params) do
    case RecordQuery.current().read(actor, name, params) do
      {:ok, result} -> result
      _ -> nil
    end
  end
end
