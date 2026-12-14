defmodule Crm.Metrics do
  @moduledoc "The active catalogue and latest Settings draft share a transactional row."
  use Crm.Contracts.OrganizationMetrics, read_model: :metrics
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias Crm.Contracts.OrganizationMetrics
  alias Crm.CustomFields.Rules
  @opts [log: false, telemetry_event: nil]
  @models ~w(metrics metric_history metric_references)
  @names Enum.map(@models, &("crm.organization_metrics:read_model:" <> &1))
  @actions ~w(define_metric revise_metric activate_manual_metric set_metric_enabled restore_metric_version)
  @impl true
  def definition_created(e), do: project(e, true)
  @impl true
  def draft_revised(e), do: project(e, true)
  @impl true
  def version_restored(e), do: project(e, true)
  @impl true
  def manual_version_activated(e), do: project(e, false)
  @impl true
  def enablement_changed(e), do: project(e, false)
  @impl true
  def reset, do: Crm.ReadModels.reset(table(:metrics))

  def table(model),
    do: %Crm.ReadModels{
      contract: OrganizationMetrics,
      read_model: model,
      table: Atom.to_string(model),
      key: :metric_id
    }

  def data(e) do
    Map.take(
      e,
      ~w(metric_id definition version revision active_version effective_date enabled source_version)a
    )
    |> Map.update!(:definition, &Map.from_struct/1)
    |> Jason.encode!()
    |> Jason.decode!()
  end

  defp project(e, draft) do
    old =
      repo().one(
        from(m in "metrics",
          where: m.metric_id == ^e.metric_id,
          select: map(m, [:data, :active])
        ),
        @opts
      )

    snapshot = Map.delete(data(e), "source_version")
    policy = Map.take(snapshot, ~w(revision active_version effective_date enabled))
    latest = if draft, do: snapshot, else: Map.merge(old.data, policy)
    active = if draft, do: old && old.active && Map.merge(old.active, policy), else: snapshot

    row = %{
      metric_id: e.metric_id,
      record_kind: to_string(e.definition.record_kind),
      reserved_key: e.definition.key,
      data: latest,
      active: active,
      enabled: e.enabled
    }

    repo().insert_all(
      "metrics",
      [row],
      @opts ++
        [on_conflict: {:replace, [:data, :active, :enabled]}, conflict_target: [:metric_id]]
    )

    :ok
  end

  def ready? do
    not repo().exists?(
      from s in EhosContract.SubscriptionRecord,
        where: s.name in ^@names and s.status != "running"
    )
  end

  def available?(definition) do
    :ok = EhosContract.Store.lock(repo())
    key = Map.get(definition, :key) || Map.get(definition, "key")

    Rules.key?(key) and ready?() and
      not repo().exists?(from(m in "metrics", where: m.reserved_key == ^key), @opts)
  end

  def reference(id) do
    :ok = EhosContract.Store.lock(repo())

    if ready?() and
         repo().exists?(from(m in "metric_references", where: m.metric_id == ^id), @opts),
       do: Crm.WorkspaceViews.reference("metric:" <> id),
       else: :unverifiable
  end

  def permits?(actor, name, kind \\ :query)

  def permits?(%EhosContract.Actor{kind: :credential} = actor, name, kind),
    do: Crm.Authorizer.permits?(actor, OrganizationMetrics, "metric_id", [name], kind)

  def permits?(_, _, _), do: false
  def admin?(actor), do: Enum.any?(@actions, &permits?(actor, "crm." <> &1, :command))

  def access?(actor, "crm.list_metrics", %{"record_kind" => kind})
      when kind in ~w(company opportunity), do: Crm.CustomFields.reads?(actor, Rules.kind(kind))

  def access?(actor, "crm.find_metric", params) do
    Enum.all?([:company, :opportunity], &Crm.CustomFields.reads?(actor, &1)) or
      visible_metric?(actor, params["metric_id"], params["version"])
  end

  def access?(_, _, _), do: true

  # Only a row the caller can actually read may distinguish an ID from a missing one.
  defp visible_metric?(actor, id, version) when is_nil(version) or is_integer(version),
    do: not is_nil(find(actor, id, version, OrganizationMetrics.ReadModels.MetricHistory.Row))

  # Match the EHOS codec limit before parsing an untrusted query string.
  defp visible_metric?(actor, id, text) when is_binary(text) and byte_size(text) <= 20 do
    case Integer.parse(text) do
      {version, ""} -> visible_metric?(actor, id, version)
      _ -> false
    end
  end

  defp visible_metric?(_, _, _), do: false

  defp kind(id),
    do:
      repo().one(from(m in "metrics", where: m.metric_id == ^id, select: m.record_kind), @opts)
      |> Rules.kind()

  def list(actor, params, row, settings \\ false)

  def list(actor, %{record_kind: kind, page: page, page_size: n}, row, settings)
      when page in 1..1_000_000 and n in 1..100 do
    if permits?(actor, "crm.list_metrics") and Crm.CustomFields.reads?(actor, kind) and ready?() do
      q =
        from m in "metrics",
          where: m.record_kind == ^to_string(kind),
          order_by: m.metric_id,
          limit: ^n,
          offset: ^((page - 1) * n)

      catalogue(q, row, settings and admin?(actor))
    else
      []
    end
  end

  def list(_, _, _, _), do: []

  defp catalogue(q, row, true), do: Crm.ReadModels.rows(table(:metrics), q, row, @opts)

  defp catalogue(q, row, false) do
    visible = from m in q, where: m.enabled and not is_nil(m.active), select: %{data: m.active}
    Crm.ReadModels.rows(table(:metrics), subquery(visible), row, @opts)
  end

  def find(actor, id, version, row) do
    with true <- permits?(actor, "crm.find_metric") and Rules.id?(id) and ready?(),
         true <- Crm.CustomFields.reads?(actor, kind(id)),
         true <- is_nil(version) or version in 1..9_223_372_036_854_775_807 do
      current = from m in "metrics", where: m.metric_id == ^id

      if version && admin?(actor) do
        history =
          from h in "metric_history",
            where: h.metric_id == ^id and h.version == ^version,
            order_by: [desc: h.revision],
            limit: 1

        List.first(Crm.ReadModels.rows(table(:metric_history), history, row, @opts))
      else
        Enum.find(catalogue(current, row, false), &(is_nil(version) or &1.version == version))
      end
    else
      _ -> nil
    end
  end

  def table?(actor, id) do
    with %{definition: %{record_kind: :company, surfaces: surfaces}} <-
           find(actor, id, nil, OrganizationMetrics.ReadModels.MetricHistory.Row) do
      "table" in surfaces
    else
      _ -> false
    end
  end

  def matches?(id, name, params) do
    q =
      from e in EhosContract.Event,
        where: e.contract == "crm.organization_metrics" and e.command_id == ^id,
        select: e.payload

    with %{} = data <- repo().one(q, @opts),
         revision when is_integer(revision) <- Map.get(params, "expected_revision", 0) do
      data["revision"] == revision + 1 and
        (name != "crm.activate_manual_metric" or params["confirmed"] == true) and
        Enum.all?(Map.drop(params, ["expected_revision", "confirmed"]), fn {k, v} ->
          data[k] == v
        end)
    else
      _ -> false
    end
  end
end
