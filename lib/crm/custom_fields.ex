defmodule Crm.CustomFields do
  @moduledoc "Current definitions, reservations and authorized lookups."
  use Crm.Contracts.CustomFields, read_model: :custom_fields
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias Crm.CustomFields.Rules
  alias Crm.Authorizer
  @opts [log: false, telemetry_event: nil]
  @models ~w(custom_fields custom_field_versions field_dependencies)
  @names Enum.map(@models, &("crm.custom_fields:read_model:" <> &1))
  @contracts %{
    company: Crm.Contracts.Companies,
    person: Crm.Contracts.People,
    opportunity: Crm.Contracts.Opportunities
  }
  @impl true
  def defined(e), do: project(e, :active)
  @impl true
  def revised(e), do: project(e, :active)
  @impl true
  def archived(e), do: project(e, :archived)
  @impl true
  def reset, do: Crm.ReadModels.reset(table(:custom_fields))

  def table(model),
    do: %Crm.ReadModels{
      contract: Crm.Contracts.CustomFields,
      read_model: model,
      table: Atom.to_string(model),
      key: :field_id
    }

  def data(e, status) do
    Map.take(
      e,
      ~w(field_id record_kind key name description field_type constraints read_scope edit_scope version)a
    )
    |> Map.put(:status, status)
    |> Jason.encode!()
    |> Jason.decode!()
  end

  defp project(e, status) do
    row = %{
      field_id: e.field_id,
      record_kind: to_string(e.record_kind),
      reserved_key: e.key,
      reserved_name: Rules.normalize(e.name),
      status: to_string(status),
      data: data(e, status)
    }

    repo().insert_all(
      "custom_fields",
      [row],
      @opts ++
        [on_conflict: {:replace, Map.keys(row) -- [:field_id]}, conflict_target: [:field_id]]
    )

    :ok
  end

  @doc "Compare only the authenticated command receipt with its original event."
  @spec matches?(String.t(), String.t(), map()) :: boolean()
  def matches?(id, name, params) do
    query =
      from e in EhosContract.Event,
        where: e.contract == "crm.custom_fields" and e.command_id == ^id,
        select: e.payload

    with %{} = data <- repo().one(query, @opts) do
      data["version"] == Map.get(params, "expected_version", 0) + 1 and
        Enum.all?(Map.delete(params, "expected_version"), fn {k, v} -> data[k] == v end) and
        (name == "crm.archive_custom_field" or data["description"] == params["description"])
    else
      _ -> false
    end
  end

  def ready? do
    not repo().exists?(
      from s in EhosContract.SubscriptionRecord,
        where: s.name in ^@names and s.status != "running"
    )
  end

  def reservations(c) do
    :ok = EhosContract.Store.lock(repo())
    kind = Map.get_lazy(c, :record_kind, fn -> record_kind(c.field_id) end)
    ok = ready?()
    name = Rules.normalize(c.name)
    fields = from f in "custom_fields", where: f.record_kind == ^(kind || "")

    available =
      ok and
        not repo().exists?(
          from(f in fields, where: f.field_id != ^c.field_id and f.reserved_name == ^name),
          @opts
        )

    key_available =
      ok and not reserved?(kind, c[:key]) and
        not repo().exists?(from(f in fields, where: f.reserved_key == ^(c[:key] || "")), @opts)

    if Map.has_key?(c, :key),
      do: %{key_available: key_available, name_available: available},
      else: %{name_available: available}
  end

  defp reserved?(kind, key) do
    contract = @contracts[Rules.kind(kind || "")]

    contract != nil and
      (key in ~w(id status created_at updated_at) or
         Enum.any?(EhosContract.Model.fetch(contract).read_models, fn m ->
           Enum.any?(m.fields, &(to_string(&1.name) == key))
         end))
  end

  @spec definition(String.t()) :: map() | nil
  def definition(id),
    do: repo().one(from(f in "custom_fields", where: f.field_id == ^id, select: f.data), @opts)

  def record_kind(id),
    do:
      repo().one(
        from(f in "custom_fields", where: f.field_id == ^id, select: f.record_kind),
        @opts
      )

  def permits?(%EhosContract.Actor{kind: :credential} = actor, name),
    do: Authorizer.permits?(actor, Crm.Contracts.CustomFields, "field_id", ["crm." <> name])

  def permits?(_, _), do: false
  def reads?(actor, :company), do: Authorizer.companies?(actor)
  def reads?(actor, :person), do: Authorizer.people?(actor)

  def reads?(actor, :opportunity),
    do:
      Authorizer.permits?(
        actor,
        Crm.Contracts.Opportunities,
        "opportunity_id",
        ~w(crm.list_opportunities crm.find_opportunity)
      )

  def reads?(_, _), do: false

  def list(actor, %{limit: n, cursor: cursor, record_kind: k, status: status}, row)
      when n in 1..100 do
    if permits?(actor, "list_custom_fields") and reads?(actor, k) and
         (cursor == "start" or Rules.id?(cursor)) and ready?() do
      start = if cursor == "start", do: "", else: cursor

      query =
        from f in "custom_fields",
          where:
            f.record_kind == ^to_string(k) and f.status == ^to_string(status) and
              f.field_id > ^start,
          order_by: f.field_id,
          limit: ^n

      Crm.ReadModels.rows(table(:custom_fields), query, row, @opts)
    else
      []
    end
  end

  def list(_, _, _), do: []

  def find(actor, id, version, row) do
    with true <- permits?(actor, "find_custom_field") and Rules.id?(id) and ready?(),
         kind when is_binary(kind) <- record_kind(id),
         true <- reads?(actor, Rules.kind(kind)),
         true <- is_nil(version) or version in 1..9_223_372_036_854_775_807 do
      q =
        from f in "custom_field_versions",
          where: f.field_id == ^id,
          order_by: [desc: f.version],
          limit: 1

      q = if version, do: where(q, [f], f.version == ^version), else: q
      List.first(Crm.ReadModels.rows(table(:custom_field_versions), q, row, @opts))
    else
      _ -> nil
    end
  end

  def active?(actor, kind, id) do
    permits?(actor, "find_custom_field") and reads?(actor, kind) and Rules.id?(id) and ready?() and
      repo().exists?(
        from(f in "custom_fields",
          where: f.field_id == ^id and f.status == "active" and f.record_kind == ^to_string(kind)
        ),
        @opts
      )
  end
end
