defmodule Crm.Metrics.Metric do
  @moduledoc "Drafts and active policy advance independently."
  use Crm.Contracts.OrganizationMetrics, aggregate: :metric
  alias Crm.CustomFields.Rules

  @impl true
  def define_metric(c, s) do
    cond do
      s.revision != 0 or not Rules.id?(c.metric_id) ->
        reject(:immutable_metric_identity)

      not c.key_available ->
        reject(:unique_metric_key)

      true ->
        with :ok <- validate(c.definition),
             do:
               emit(%DefinitionCreated{
                 metric_id: c.metric_id,
                 definition: c.definition,
                 version: 1,
                 revision: s.revision + 1,
                 active_version: nil,
                 effective_date: nil,
                 enabled: false
               })
    end
  end

  @impl true
  def revise_metric(c, s) do
    with :ok <- current(c, s),
         :ok <- compatible(c.definition, hd(s.versions)),
         :ok <- validate(c.definition) do
      emit(%DraftRevised{
        metric_id: c.metric_id,
        definition: c.definition,
        version: length(s.versions) + 1,
        revision: s.revision + 1,
        active_version: s.active_version,
        effective_date: s.effective_date,
        enabled: s.enabled
      })
    end
  end

  @impl true
  def restore_metric_version(c, s) do
    with :ok <- current(c, s),
         true <-
           c.source_version > 0 and c.source_version < length(s.versions) and
             c.source_version != s.active_version,
         d = Enum.at(s.versions, c.source_version - 1),
         :ok <- compatible(d, hd(s.versions)),
         :ok <- scope(d) do
      emit(%VersionRestored{
        metric_id: c.metric_id,
        definition: d,
        version: length(s.versions) + 1,
        revision: s.revision + 1,
        active_version: s.active_version,
        effective_date: s.effective_date,
        enabled: s.enabled,
        source_version: c.source_version
      })
    else
      false -> reject(:restorable_metric_version)
      refusal -> refusal
    end
  end

  @impl true
  def activate_manual_metric(c, s) do
    with :ok <- current(c, s),
         true <-
           c.confirmed and c.version == length(s.versions) and c.version != s.active_version and
             not is_nil(c.effective_date),
         d = List.last(s.versions),
         :manual <- d.mode,
         :ok <- resolved(c.reference, d) do
      emit(%ManualVersionActivated{
        metric_id: c.metric_id,
        definition: d,
        version: c.version,
        revision: s.revision + 1,
        active_version: c.version,
        effective_date: c.effective_date,
        enabled: s.enabled
      })
    else
      false -> reject(:activatable_metric_version)
      :formula -> reject(:manual_metric_only)
      refusal -> refusal
    end
  end

  @impl true
  def set_metric_enabled(c, s) do
    with :ok <- current(c, s),
         true <- not is_nil(s.active_version),
         d = Enum.at(s.versions, s.active_version - 1),
         :ok <- if(c.enabled, do: resolved(c.reference, d), else: :ok) do
      emit(%EnablementChanged{
        metric_id: c.metric_id,
        definition: d,
        version: s.active_version,
        revision: s.revision + 1,
        active_version: s.active_version,
        effective_date: s.effective_date,
        enabled: c.enabled
      })
    else
      false -> reject(:activatable_metric_version)
      refusal -> refusal
    end
  end

  defp current(%{expected_revision: r}, %{revision: r}) when r > 0, do: :ok
  defp current(_, _), do: reject(:current_metric_revision)
  defp resolved(:clear, _), do: :ok

  defp resolved(ref, d) do
    if ref == :referenced and "table" in d.surfaces,
      do: :ok,
      else: reject(:resolved_metric_dependencies)
  end

  defp compatible(d, first) do
    cond do
      d.key != first.key or d.record_kind != first.record_kind ->
        reject(:immutable_metric_identity)

      d.mode != first.mode or d.output_type != first.output_type ->
        reject(:compatible_metric_revision)

      true ->
        :ok
    end
  end

  defp scope(%{read_scope: "explicit_grants"}), do: :ok
  defp scope(_), do: reject(:permitted_metric_scope)

  defp validate(d) do
    if Rules.key?(d.key) and reserved?(d) and Rules.label?(d.name) and
         Rules.label?(d.abbreviation) and
         byte_size(d.abbreviation) <= 24 and byte_size(d.meaning) <= 1024 and
         String.trim(d.meaning) != "" and
         d.surfaces != [] and Enum.uniq(d.surfaces) == d.surfaces and
         Enum.all?(d.surfaces, &(&1 in ~w(table detail))) and
         (d.aggregation in ~w(none average min max) or
            (d.aggregation == "sum" and d.output_type != :percent)) do
      scope(d)
    else
      reject(:valid_metric_definition)
    end
  end

  defp reserved?(d) do
    labels =
      Enum.map(
        [d.key, d.name, d.abbreviation],
        &(Rules.normalize(&1) |> String.replace(~r/[^a-z0-9]/, ""))
      )

    Enum.all?(labels, fn
      x when x in ~w(annualrevenue customerannualrevenue) ->
        false

      x when x in ~w(abv arr) ->
        d.key == x and d.output_type == :money and d.record_kind == :company

      _ ->
        true
    end)
  end

  @impl true
  def evolve(s, e) do
    versions =
      if e.version > length(s.versions), do: s.versions ++ [e.definition], else: s.versions

    struct!(
      s,
      Map.put(
        Map.take(e, [:revision, :active_version, :effective_date, :enabled]),
        :versions,
        versions
      )
    )
  end
end
