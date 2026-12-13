defmodule CrmWeb.PersonPreview do
  @moduledoc "Viewer-specific details for the current People page and one independently selected person."
  alias CrmWeb.{ContractCall, RecordQuery}
  alias CrmWeb.Live.Records

  @spec load(map(), String.t() | nil, pos_integer()) :: map()
  def load(%{paused: true}, _, _), do: empty()

  def load(a, id, page) do
    person = selected(a.actor, id)
    people = Enum.uniq_by(List.wrap(person) ++ a.rows, & &1.person_id)
    active = for %{deleted_at: nil, person_id: key} <- people, do: key
    owners = Map.new(people, &{&1.person_id, owner(a.actor, &1.person_id)})

    %{
      preview_id: id,
      previewed: person,
      previewed_company: if(a.opts.picker, do: company(a.actor, person)),
      owners: owners,
      contacts: contacts(a.actor, active),
      deals: opportunities(a.actor, person, page),
      deal_page: page
    }
  end

  defp empty do
    %{
      preview_id: nil,
      previewed: nil,
      previewed_company: nil,
      owners: %{},
      contacts: %{},
      deals: nil,
      deal_page: 1
    }
  end

  defp selected(_, nil), do: nil

  defp selected(actor, id) do
    case read(actor, "crm.find_person", %{person_id: id}) do
      %{person_id: ^id} = person -> person
      _ -> nil
    end
  end

  defp company(_, nil), do: nil
  defp company(_, %{company_id: nil}), do: nil

  defp company(actor, %{company_id: id}) do
    case read(actor, "crm.find_company", %{company_id: id}) do
      %{company_id: ^id, name: name} -> Records.name(name, "Unnamed company")
      _ -> nil
    end
  end

  defp owner(actor, id) do
    case read(actor, "crm.find_person_ownership", %{person_id: id}) do
      %{person_id: ^id, owner_id: owner} -> owner
      _ -> :unavailable
    end
  end

  defp contacts(_, []), do: %{}

  defp contacts(actor, ids) do
    case read(actor, "crm.last_contacts", %{kind: :person, record_ids: ids}) do
      rows when is_list(rows) -> Map.new(rows, &{&1.record_id, &1})
      _ -> %{}
    end
  end

  defp opportunities(actor, %{person_id: id, deleted_at: nil}, page) do
    case read(actor, "crm.opportunities_of_person", %{person_id: id, page: page}) do
      rows when is_list(rows) -> rows
      :denied -> nil
      _ -> :unavailable
    end
  end

  defp opportunities(_, _, _), do: nil

  defp read(actor, name, params) do
    if ContractCall.can?(actor, name) and not Map.has_key?(actor.scopes, name) do
      query(actor, name, params)
    else
      :denied
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> :unavailable
  end

  defp query(actor, name, params) do
    case RecordQuery.current().read(actor, name, params) do
      {:ok, result} -> result
      {:error, reason} when reason in [:missing_capability, :outside_scope] -> :denied
      _ -> :unavailable
    end
  end
end
