defmodule Crm.Authorizer do
  @moduledoc """
  Directory searches and pages require their own grant plus permission to list and open records.
  EHOS decides and records each check, including the first refusal.
  """

  @behaviour EhosContract.Authorizer

  alias EhosContract.{Actor, Auth, Authorizer, Model}

  @impl true
  @spec authorize(Actor.t(), Authorizer.Request.t()) :: :ok | {:error, Authorizer.reason()}
  def authorize(actor, %{kind: :query, capability: capability} = request)
      when capability in ["crm.search_companies", "crm.page_companies"],
      do: search(actor, request, "company_id", "crm.list_companies", "crm.find_company")

  def authorize(actor, %{kind: :query, capability: capability} = request)
      when capability in ["crm.search_people", "crm.page_people"],
      do: search(actor, request, "person_id", "crm.list_people", "crm.find_person")

  def authorize(actor, %{kind: :query, capability: "crm.search_tasks"} = request),
    do: search(actor, request, "task_id", "crm.list_tasks", "crm.find_task")

  def authorize(actor, %{kind: :query, capability: "crm.search_opportunities"} = request),
    do: search(actor, request, "opportunity_id", "crm.list_opportunities", "crm.find_opportunity")

  def authorize(actor, request), do: Auth.authorize(actor, request)

  @doc "Check both company grants before using the relationship in a people page."
  @spec companies?(Actor.t()) :: boolean()
  def companies?(actor) do
    contract = Crm.Contracts.Companies
    model = Model.fetch(contract)
    declared = Model.capabilities(contract)

    Enum.all?(~w(crm.list_companies crm.find_company), fn capability ->
      request = %Authorizer.Request{
        kind: :query,
        capability: capability,
        contract: contract,
        contract_id: model.id,
        version: model.version
      }

      check(actor, request, "company_id", declared) == :ok
    end)
  end

  defp search(actor, request, dimension, list, find) do
    declared = Model.capabilities(request.contract)

    with :ok <- check(actor, request, dimension, declared),
         :ok <- check(actor, %{request | capability: list}, dimension, declared) do
      check(actor, %{request | capability: find}, dimension, declared)
    end
  end

  # No ID is supplied by a name search. EHOS refuses a missing value for a scoped
  # request. Never pass a restricted credential as an unrestricted request, even
  # when the directory contract does not yet declare that scope.
  defp check(actor, request, dimension, declared) do
    unrestricted =
      is_nil(request.scope) and match?(%{kind: :query, scope: nil}, declared[request.capability]) and
        not Map.has_key?(actor.scopes, request.capability)

    scope = if unrestricted, do: nil, else: {dimension, nil}
    Auth.authorize(actor, %{request | scope: scope})
  end
end
