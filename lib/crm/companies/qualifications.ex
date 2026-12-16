defmodule Crm.Companies.Qualifications do
  @moduledoc "Company qualification values and independent revisions folded in stream order."
  use Crm.Contracts.Companies, read_model: :company_qualifications
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias Crm.Authorizer
  alias EhosContract.Event
  @table "company_qualifications"
  @read ~w(crm.list_companies crm.find_company crm.list_company_qualifications)
  @fields %{
    set_company_icp: {:icp, :icp_revision},
    clear_company_icp: {:icp, :icp_revision},
    set_company_employee_count: {:employee_count, :employee_count_revision},
    clear_company_employee_count: {:employee_count, :employee_count_revision},
    set_company_industry: {:industry_id, :industry_revision},
    clear_company_industry: {:industry_id, :industry_revision}
  }
  @writes Enum.map(Map.keys(@fields), &"crm.#{&1}")
  @spec commands() :: [atom()]
  def commands, do: Map.keys(@fields)
  @spec writes() :: [binary()]
  def writes, do: @writes
  @spec allowed?(term(), binary()) :: boolean()
  def allowed?(actor, "crm.list_company_qualifications"),
    do: Enum.all?(@read, &Authorizer.direct?(actor, &1))

  def allowed?(actor, name) when name in @writes do
    allowed?(actor, "crm.list_company_qualifications") and Authorizer.direct?(actor, name) and
      Authorizer.direct?(actor, "crm.edit_company") and
      (not String.ends_with?(name, "_industry") or
         Authorizer.direct?(actor, "crm.get_industry_tree"))
  end

  def allowed?(_, _), do: false

  @impl true
  def added(e) do
    {1, _} = repo().insert_all(@table, [%{company_id: e.company_id}])
    :ok
  end

  @impl true
  def deleted(e), do: advance(e, :lifecycle_revision, [])
  @impl true
  def restored(e), do: advance(e, :lifecycle_revision, [])
  @impl true
  def destroyed(e) do
    repo().delete_all(by_id(e.company_id))
    :ok
  end

  @impl true
  def company_icp_set(e), do: advance(e, :icp_revision, icp: e.icp)
  @impl true
  def company_icp_cleared(e), do: advance(e, :icp_revision, icp: nil)
  @impl true
  def company_industry_set(e), do: advance(e, :industry_revision, industry_id: e.industry_id)
  @impl true
  def company_industry_cleared(e), do: advance(e, :industry_revision, industry_id: nil)
  @impl true
  def company_employee_count_set(e),
    do: advance(e, :employee_count_revision, employee_count: e.employee_count)

  @impl true
  def company_employee_count_cleared(e),
    do: advance(e, :employee_count_revision, employee_count: nil)

  @impl true
  def reset do
    repo().delete_all(@table)
    :ok
  end

  defp by_id(id), do: from(q in @table, where: q.company_id == ^id)

  defp advance(e, revision, values) do
    {1, _} =
      repo().update_all(by_id(e.company_id), [set: values, inc: [{revision, 1}]], log: false)

    :ok
  end

  @spec ready?() :: boolean()
  def ready? do
    names = ~w(crm.companies:read_model:companies crm.companies:read_model:company_qualifications)

    not repo().exists?(
      from s in EhosContract.SubscriptionRecord, where: s.name in ^names and s.status != "running"
    )
  end

  @spec tree_ready?() :: boolean()
  def tree_ready? do
    not repo().exists?(
      from s in EhosContract.SubscriptionRecord,
        where: s.name == "crm.industries:read_model:industry_directory" and s.status != "running"
    )
  end

  @spec complete?() :: boolean()
  def complete? do
    ready?() and
      not repo().exists?(
        from c in "companies",
          left_join: q in @table,
          on: q.company_id == c.company_id,
          where: is_nil(q.company_id)
      )
  end

  @spec facts(atom(), map()) :: map()
  def facts(name, c) do
    {field, rev} = Map.fetch!(@fields, name)

    row =
      if ready?(),
        do:
          repo().one(
            from q in by_id(c.company_id),
              join: company in "companies",
              on: q.company_id == company.company_id and not company.deleted,
              select: {field(q, ^field), field(q, ^rev), q.lifecycle_revision}
          )

    current =
      match?({_, r, l} when r == c.expected_revision and l == c.expected_lifecycle_revision, row)

    base = %{revision_current: current}

    cond do
      name == :set_company_industry ->
        tree = Crm.Industries.Directory.current()

        Map.merge(base, %{
          tree_current: tree_ready?() and tree.version == c.expected_tree_version,
          industry_available:
            Enum.any?(tree.industries, &(&1.industry_id == c.industry_id and not &1.archived))
        })

      Map.has_key?(c, field) ->
        base

      true ->
        Map.put(base, :value_present, match?({v, _, _} when not is_nil(v), row))
    end
  end

  @spec list(map(), struct()) :: [struct()]
  def list(p, actor) do
    ids = String.split(p.record_ids, ",", parts: 101)

    if length(ids) <= 100 and Enum.uniq(ids) == ids and
         Enum.all?(ids, &Crm.CustomFields.Rules.id?/1) and ready?() do
      visible = Authorizer.direct?(actor, "crm.get_industry_tree")

      query =
        from c in "companies",
          join: q in @table,
          on: c.company_id == q.company_id,
          where: c.company_id in ^ids and c.deleted == ^(p.in_trash == true),
          select: %{
            company_id: q.company_id,
            icp: q.icp,
            employee_count: q.employee_count,
            icp_revision: q.icp_revision,
            employee_count_revision: q.employee_count_revision,
            lifecycle_revision: q.lifecycle_revision
          }

      query =
        if visible,
          do:
            select_merge(query, [_, q], %{
              industry_id: q.industry_id,
              industry_revision: q.industry_revision
            }),
          else: query

      rows = Map.new(repo().all(query, log: false), &{&1.company_id, struct!(Row, &1)})
      for id <- ids, row = rows[id], do: row
    else
      []
    end
  end

  # Only successful commands reserve a key. At the original append position
  # every earlier field change and lifecycle transition advanced its counter once.
  @spec matches?(binary(), binary(), map()) :: boolean()
  def matches?(id, "crm." <> action, params) do
    {field, _} = Map.fetch!(@fields, String.to_existing_atom(action))
    event = repo().one!(from e in Event, where: e.command_id == ^id)
    fact = EhosContract.Consumer.decode!(event)
    stem = String.replace_suffix(to_string(field), "_id", "")
    changes = ["crm.companies.company_#{stem}_set", "crm.companies.company_#{stem}_cleared"]

    prior =
      from e in Event, where: e.stream_id == ^event.stream_id and e.position < ^event.position

    {revision, life} =
      repo().one!(
        from e in prior,
          select:
            {filter(count(), e.type in ^changes),
             filter(count(), e.type in ["crm.companies.deleted", "crm.companies.restored"])}
      )

    expected = %{
      "company_id" => fact.company_id,
      "expected_revision" => revision,
      "expected_lifecycle_revision" => life
    }

    expected =
      if Map.has_key?(fact, field),
        do: Map.put(expected, to_string(field), Map.fetch!(fact, field)),
        else: expected

    if action == "set_company_industry" do
      v =
        repo().aggregate(
          from(e in Event,
            where: e.contract == "crm.industries" and e.position < ^event.position
          ),
          :count
        )

      Map.put(expected, "expected_tree_version", v) === params
    else
      expected === params
    end
  end
end

defmodule Crm.Companies.ListCompanyQualifications do
  @moduledoc "Ordered qualification rows for one company state."
  use Crm.Contracts.Companies, query: :list_company_qualifications
  @impl true
  def list_company_qualifications(p, %{actor: actor}),
    do: Crm.ReadModels.consistent(fn -> Crm.Companies.Qualifications.list(p, actor) end)
end
