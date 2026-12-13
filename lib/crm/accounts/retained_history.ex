defmodule Crm.Accounts.RetainedHistory do
  @moduledoc """
  Request-local sharing for imported records only. Takes the verified query actor.
  An omitted connection grants no access. Positions bound the item's original import
  exclusively on both sides. Storage failures propagate to the caller.
  """
  alias Crm.Accounts.{ConnectedAccountsTable, ConnectionHistory}
  alias Crm.Contracts.{Messages, Calendar}
  alias EhosContract.{Actor, Authorizer, Model, Personal}

  @spec resolve([String.t()], :mail | :calendar, Actor.t() | nil) :: map()
  def resolve(ids, channel, %Actor{kind: :credential, subject: subject} = actor)
      when is_binary(subject) do
    if String.trim(subject) != "" and granted?(actor, channel) do
      ids
      |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
      |> Enum.uniq()
      |> policies(channel, subject)
    else
      %{}
    end
  end

  def resolve(_, _, _), do: %{}

  @doc "Additional authority required to list manual thread links."
  @spec threads?(Actor.t() | nil) :: boolean()
  def threads?(%Actor{kind: :credential, subject: subject} = actor) when is_binary(subject),
    do:
      String.trim(subject) != "" and authorized?(actor, Messages, "crm.threads_linked_to_record")

  def threads?(_), do: false

  defp granted?(actor, :mail), do: authorized?(actor, Messages, "crm.emails_of_record")
  defp granted?(actor, :calendar), do: authorized?(actor, Calendar, "crm.meetings_of_record")
  defp granted?(_, _), do: false

  defp authorized?(actor, contract, capability) do
    model = Model.fetch(contract)
    # A future scoped grant needs its record dimension before it can be used here.
    match?(%{kind: :query, scope: nil}, Model.capabilities(contract)[capability]) and
      Authorizer.run(actor, %Authorizer.Request{
        kind: :query,
        capability: capability,
        contract: contract,
        contract_id: model.id,
        version: model.version
      }) == :ok
  end

  defp policies([], _, _), do: %{}

  defp policies(ids, channel, viewer) do
    active = ConnectedAccountsTable.settings(ids)
    histories = for id <- ids, %{} = h <- [ConnectionHistory.read(id)], do: {id, h}
    from_histories(histories, active, channel, viewer)
  end

  @spec from_histories(map() | list(), map(), atom(), String.t()) :: map()
  def from_histories(histories, active, channel, viewer) do
    subjects = Enum.uniq(for {_, h} <- histories, do: {:workspace_member, h.owner_id})
    erased = Personal.erased_among(Crm.Repo, subjects)

    for {id, h} <- histories,
        {"workspace_member", h.owner_id} not in erased,
        settings = Map.fetch!(h, channel),
        is_map(settings),
        consistent?(id, h, settings, active[id]),
        into: %{} do
      {id,
       %{opened_at: h.opened_at, closed_at: h.closed_at, visibility: level(h, channel, viewer)}}
    end
  end

  defp consistent?(_, %{closed_at: pos}, _, nil), do: is_integer(pos)

  defp consistent?(
         id,
         %{closed_at: nil, owner_id: owner, provider: provider},
         settings,
         {owner, data}
       ) do
    data["connected_account_id"] == id and data["owner_id"] == owner and
      data["provider"] == Atom.to_string(provider) and
      Enum.all?(settings, fn {k, v} -> data[Atom.to_string(k)] == external(v) end)
  end

  defp consistent?(_, _, _, _), do: false
  defp external(v) when is_boolean(v), do: v
  defp external(v), do: Atom.to_string(v)
  defp level(%{owner_id: viewer}, _, viewer), do: :everything
  defp level(%{mail: %{mail_visibility: :subject}}, :mail, _), do: :subject
  defp level(%{mail: %{mail_visibility: :metadata}}, :mail, _), do: :metadata
  defp level(%{calendar: %{calendar_visibility: :metadata}}, :calendar, _), do: :metadata
  defp level(_, _, _), do: :everything
end
