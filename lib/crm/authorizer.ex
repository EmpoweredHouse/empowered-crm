defmodule Crm.Authorizer do
  @moduledoc """
  Directory searches and pages require their own grant plus permission to list and open records.
  EHOS decides and records each check, including the first refusal.
  """

  @behaviour EhosContract.Authorizer

  alias EhosContract.{Actor, Auth, Authorizer, Model}

  @values Crm.CustomValues.actions()
  @qualifications ["crm.list_company_qualifications" | Crm.Companies.Qualifications.writes()]
  @impl true
  @spec authorize(Actor.t(), Authorizer.Request.t()) :: :ok | {:error, Authorizer.reason()}
  def authorize(actor, %{contract: Crm.Contracts.OpportunityViews} = r) do
    if Crm.OpportunityViews.allowed?(actor, r.capability),
      do: Auth.authorize(actor, r),
      else:
        Auth.authorize(
          %{actor | capabilities: MapSet.delete(actor.capabilities, r.capability)},
          r
        )
  end

  def authorize(actor, %{capability: name} = r) when name in @qualifications do
    if Crm.Companies.Qualifications.allowed?(actor, name),
      do: Auth.authorize(actor, r),
      else: Auth.authorize(%{actor | capabilities: MapSet.delete(actor.capabilities, name)}, r)
  end

  def authorize(actor, %{capability: "crm.company_directory_totals"} = r) do
    if Crm.Companies.Totals.allowed?(actor),
      do: Auth.authorize(actor, r),
      else:
        Auth.authorize(
          %{actor | capabilities: MapSet.delete(actor.capabilities, r.capability)},
          r
        )
  end

  def authorize(actor, %{capability: name} = r)
      when name in ~w(crm.explain_company_metric crm.explain_opportunity_metric) do
    if Crm.Explanations.Access.allowed?(actor, name, %{}),
      do: Auth.authorize(actor, r),
      else: Auth.authorize(%{actor | capabilities: MapSet.delete(actor.capabilities, name)}, r)
  end

  def authorize(actor, %{contract: Crm.Contracts.Bookings} = r) do
    if Crm.Bookings.allowed?(actor, r.capability),
      do: Auth.authorize(actor, r),
      else:
        Auth.authorize(
          %{actor | capabilities: MapSet.delete(actor.capabilities, r.capability)},
          r
        )
  end

  def authorize(actor, %{capability: name}) when name in @values do
    {kind, op} = Crm.CustomValues.action(name)
    if Crm.CustomValues.allowed?(actor, kind, op), do: :ok, else: {:error, :missing_capability}
  end

  def authorize(actor, %{contract: contract} = request)
      when contract in [Crm.Contracts.ReportingCurrency, Crm.Contracts.Industries] do
    # An organization grant cannot be delegated or scoped. Audit refusals through EHOS too.
    if direct?(actor, request.capability) do
      Auth.authorize(actor, request)
    else
      Auth.authorize(
        %{actor | capabilities: MapSet.delete(actor.capabilities, request.capability)},
        request
      )
    end
  end

  def authorize(actor, %{contract: Crm.Contracts.OrganizationMetrics} = r),
    do: check(actor, r, "metric_id", Model.capabilities(r.contract))

  def authorize(actor, %{contract: Crm.Contracts.CustomFields} = r),
    do: check(actor, r, "field_id", Model.capabilities(r.contract))

  def authorize(actor, %{contract: Crm.Contracts.WorkspaceDirectoryViews} = request),
    do: check(actor, request, "workspace_view_id", Model.capabilities(request.contract))

  def authorize(actor, %{capability: capability} = request)
      when capability in ~w(crm.set_account_brief crm.set_account_rating crm.clear_account_rating crm.set_account_tags),
      do: check(actor, request, "company_id", Model.capabilities(request.contract))

  def authorize(actor, %{capability: "crm.find_account_context"} = request) do
    declared = Model.capabilities(request.contract)

    with :ok <- check(actor, request, "company_id", declared) do
      check(actor, %{request | capability: "crm.find_company"}, "company_id", declared)
    end
  end

  def authorize(actor, %{capability: capability} = request)
      when capability in ~w(crm.claim_person_ownership crm.release_person_ownership),
      do: check(actor, request, "person_id", Model.capabilities(request.contract))

  def authorize(actor, %{capability: "crm.find_person_ownership"} = request) do
    declared = Model.capabilities(request.contract)

    with :ok <- check(actor, request, "person_id", declared) do
      check(actor, %{request | capability: "crm.find_person"}, "person_id", declared)
    end
  end

  def authorize(actor, %{capability: capability} = request)
      when capability in ~w(crm.select_main_contact crm.clear_main_contact crm.find_company_main_contact) do
    with :ok <- check(actor, request, "company_id", Model.capabilities(request.contract)) do
      if companies?(actor) and people?(actor), do: :ok, else: {:error, :missing_capability}
    end
  end

  def authorize(actor, %{kind: :query, capability: "crm.last_contacts"} = request),
    do: check(actor, request, "record_id", Model.capabilities(request.contract))

  def authorize(actor, %{kind: :query, capability: capability} = request)
      when capability in ["crm.search_companies", "crm.page_companies"],
      do: search(actor, request, "company_id", "crm.list_companies", "crm.find_company")

  def authorize(actor, %{kind: :query, capability: capability} = request)
      when capability in ["crm.search_people", "crm.page_people"],
      do: search(actor, request, "person_id", "crm.list_people", "crm.find_person")

  def authorize(actor, %{kind: :query, capability: "crm.page_tasks"} = request) do
    if task_page?(actor),
      do: search(actor, request, "task_id", "crm.list_tasks", "crm.find_task"),
      else:
        Auth.authorize(
          %{actor | capabilities: MapSet.delete(actor.capabilities, request.capability)},
          request
        )
  end

  def authorize(actor, %{kind: :query, capability: "crm.search_tasks"} = request),
    do: search(actor, request, "task_id", "crm.list_tasks", "crm.find_task")

  def authorize(actor, %{kind: :query, capability: "crm.opportunities_of_person"} = request) do
    with :ok <-
           search(
             actor,
             request,
             "opportunity_id",
             "crm.list_opportunities",
             "crm.find_opportunity"
           ) do
      if people?(actor), do: :ok, else: {:error, :missing_capability}
    end
  end

  def authorize(actor, %{kind: :query, capability: "crm.search_opportunities"} = request),
    do: search(actor, request, "opportunity_id", "crm.list_opportunities", "crm.find_opportunity")

  def authorize(actor, request), do: Auth.authorize(actor, request)

  @spec task_page?(term()) :: boolean()
  def task_page?(actor),
    do: Enum.all?(~w(crm.page_tasks crm.list_tasks crm.find_task), &direct?(actor, &1))

  @spec direct?(term(), String.t()) :: boolean()
  def direct?(%Actor{kind: :credential, act: nil, subject: subject} = actor, name)
      when is_binary(subject) and subject != "",
      do: MapSet.member?(actor.capabilities, name) and not Map.has_key?(actor.scopes, name)

  def direct?(_, _), do: false

  @doc "Check both company grants before using the relationship in a people page."
  @spec companies?(Actor.t()) :: boolean()
  def companies?(actor) do
    permits?(
      actor,
      Crm.Contracts.Companies,
      "company_id",
      ~w(crm.list_companies crm.find_company)
    )
  end

  @spec people?(Actor.t()) :: boolean()
  def people?(actor),
    do: permits?(actor, Crm.Contracts.People, "person_id", ~w(crm.list_people crm.find_person))

  @spec permits?(Actor.t(), module(), String.t(), [String.t()]) :: boolean()
  def permits?(actor, contract, dimension, capabilities),
    do: permits?(actor, contract, dimension, capabilities, :query)

  @spec permits?(Actor.t(), module(), String.t(), [String.t()], :query | :command) :: boolean()
  def permits?(actor, contract, dimension, capabilities, kind) do
    model = Model.fetch(contract)
    declared = Model.capabilities(contract)

    Enum.all?(capabilities, fn capability ->
      request = %Authorizer.Request{
        kind: kind,
        capability: capability,
        contract: contract,
        contract_id: model.id,
        version: model.version
      }

      check(actor, request, dimension, declared) == :ok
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
      is_nil(request.scope) and
        match?(%{kind: kind, scope: nil} when kind == request.kind, declared[request.capability]) and
        not Map.has_key?(actor.scopes, request.capability)

    scope = if unrestricted, do: nil, else: {dimension, nil}
    Auth.authorize(actor, %{request | scope: scope})
  end
end
