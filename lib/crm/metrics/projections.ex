defmodule Crm.Metrics.History do
  @moduledoc false
  use Crm.Contracts.OrganizationMetrics, read_model: :metric_history
  @impl true
  def definition_created(e), do: project(e)
  @impl true
  def draft_revised(e), do: project(e)
  @impl true
  def manual_version_activated(e), do: project(e)
  @impl true
  def enablement_changed(e), do: project(e)
  @impl true
  def version_restored(e), do: project(e)
  @impl true
  def reset, do: Crm.ReadModels.reset(Crm.Metrics.table(:metric_history))

  defp project(e) do
    Crm.ReadModels.repo().insert_all(
      "metric_history",
      [
        %{
          metric_id: e.metric_id,
          version: e.version,
          revision: e.revision,
          data: Crm.Metrics.data(e)
        }
      ],
      on_conflict: :nothing,
      log: false,
      telemetry_event: nil
    )

    :ok
  end
end

defmodule Crm.Metrics.References do
  @moduledoc false
  use Crm.Contracts.OrganizationMetrics, read_model: :metric_references
  @impl true
  def definition_created(e), do: project(e)
  @impl true
  def draft_revised(e), do: project(e)
  @impl true
  def manual_version_activated(e), do: project(e)
  @impl true
  def enablement_changed(e), do: project(e)
  @impl true
  def version_restored(e), do: project(e)
  @impl true
  def reset, do: Crm.ReadModels.reset(Crm.Metrics.table(:metric_references))

  defp project(e) do
    Crm.ReadModels.repo().insert_all("metric_references", [%{metric_id: e.metric_id}],
      on_conflict: :nothing,
      log: false,
      telemetry_event: nil
    )

    :ok
  end
end

defmodule Crm.Metrics.Find do
  @moduledoc false
  use Crm.Contracts.OrganizationMetrics, query: :find_metric
  @impl true
  def find_metric(p, %{actor: actor}), do: Crm.Metrics.find(actor, p.metric_id, p.version, Row)
end

defmodule Crm.Metrics.ListMetrics do
  @moduledoc false
  use Crm.Contracts.OrganizationMetrics, query: :list_metrics
  @impl true
  def list_metrics(p, %{actor: actor}), do: Crm.Metrics.list(actor, p, Row)
end

defmodule Crm.Metrics.Dependencies do
  @moduledoc false
  use Crm.Contracts.OrganizationMetrics, query: :metric_dependencies
  @impl true
  def metric_dependencies(%{metric_id: id}, %{actor: actor}) do
    if Crm.Metrics.permits?(actor, "crm.metric_dependencies") and Crm.CustomFields.Rules.id?(id) do
      {:ok, ref} = Crm.ReadModels.repo().transaction(fn -> Crm.Metrics.reference(id) end)
      %Row{metric_id: id, status: if(ref == :clear, do: :clear, else: :blocked)}
    end
  end
end

defmodule Crm.Metrics.FormulaHistory do
  @moduledoc "Immutable packages and policy changes, in stream order."
  use Crm.Contracts.OrganizationMetrics, read_model: :metric_formula_history
  alias Crm.Metrics
  @impl true
  def metric_formula_saved(e),
    do:
      write(
        :metric_formula_history,
        e,
        Map.merge(Metrics.data(e), Map.take(e, [:formula_json, :review_digest]))
      )

  @impl true
  def metric_formula_activated(e),
    do:
      write(
        :metric_formula_history,
        e,
        Map.merge(Metrics.data(e), Map.take(e, [:review_digest, :field_ids]))
      )

  @impl true
  def reset, do: Crm.ReadModels.reset(Metrics.table(:metric_formula_history))

  def write(table, e, data) do
    Crm.ReadModels.repo().insert_all(
      Atom.to_string(table),
      [%{metric_id: e.metric_id, revision: e.revision, data: data}],
      on_conflict: :nothing,
      log: false,
      telemetry_event: nil
    )

    :ok
  end
end

defmodule Crm.Metrics.FormulaDependencies do
  @moduledoc "The newest activation replaces the entire previous set, including when empty."
  use Crm.Contracts.OrganizationMetrics, read_model: :metric_formula_dependencies
  @impl true
  def metric_formula_activated(e),
    do:
      Crm.Metrics.FormulaHistory.write(
        :metric_formula_dependencies,
        e,
        Map.take(e, [:metric_id, :revision, :version, :field_ids, :review_digest])
      )

  @impl true
  def reset, do: Crm.ReadModels.reset(Crm.Metrics.table(:metric_formula_dependencies))
end

defmodule Crm.Metrics.FindFormula do
  @moduledoc false
  use Crm.Contracts.OrganizationMetrics, query: :find_metric_formula
  @impl true
  def find_metric_formula(p, %{actor: actor}),
    do: Crm.Metrics.Review.find(actor, p.metric_id, p.version, Row)
end
