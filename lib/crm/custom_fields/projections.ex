defmodule Crm.CustomFields.Versions do
  @moduledoc "One snapshot per event, including the final archive."
  use Crm.Contracts.CustomFields, read_model: :custom_field_versions
  @impl true
  def defined(e), do: project(e, :active)
  @impl true
  def revised(e), do: project(e, :active)
  @impl true
  def archived(e), do: project(e, :archived)

  @doc "Require the exact event and matching version row, including historical bindings."
  @spec verified(struct()) :: map()
  def verified(event) do
    e = EhosContract.Consumer.decode!(event)
    data = Crm.CustomFields.data(e, :active)
    true = not String.ends_with?(event.type, ".archived") and e.version == event.stream_version
    import Ecto.Query

    ^data =
      Crm.ReadModels.repo().one!(
        from(f in "custom_field_versions",
          where: f.field_id == ^e.field_id and f.version == ^e.version,
          select: f.data
        ),
        log: false,
        telemetry_event: nil
      )

    data
  end

  defp project(e, status) do
    Crm.ReadModels.repo().insert_all(
      "custom_field_versions",
      [%{field_id: e.field_id, version: e.version, data: Crm.CustomFields.data(e, status)}],
      log: false,
      telemetry_event: nil,
      on_conflict: :nothing
    )

    :ok
  end

  @impl true
  def reset, do: Crm.ReadModels.reset(Crm.CustomFields.table(:custom_field_versions))
end

defmodule Crm.CustomFields.Dependencies do
  @moduledoc "Only field identities persist. Dependency checks always reopen current sealed definitions."
  use Crm.Contracts.CustomFields, read_model: :field_dependencies
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  @impl true
  def defined(e), do: project(e)
  @impl true
  def revised(e), do: project(e)
  @impl true
  def archived(e), do: project(e)

  defp project(e) do
    repo().insert_all("field_dependencies", [%{field_id: e.field_id}], on_conflict: :nothing)
    :ok
  end

  @impl true
  def reset, do: Crm.ReadModels.reset(Crm.CustomFields.table(:field_dependencies))

  def status(id) do
    {:ok, result} =
      repo().transaction(fn ->
        :ok = EhosContract.Store.lock(repo())

        if repo().exists?(from d in "field_dependencies", where: d.field_id == ^id) do
          if Crm.CustomFields.ready?() and Crm.WorkspaceViews.clear?(id) and
               Crm.Metrics.Timeline.clear?(id),
             do: :clear,
             else: :blocked
        end
      end)

    result
  end
end

defmodule Crm.CustomFields.ListFields do
  @moduledoc false
  use Crm.Contracts.CustomFields, query: :list_custom_fields
  @impl true
  def list_custom_fields(p, %{actor: actor}), do: Crm.CustomFields.list(actor, p, Row)
end

defmodule Crm.CustomFields.Find do
  @moduledoc false
  use Crm.Contracts.CustomFields, query: :find_custom_field
  @impl true
  def find_custom_field(p, %{actor: actor}),
    do: Crm.CustomFields.find(actor, p.field_id, p.version, Row)
end

defmodule Crm.CustomFields.Check do
  @moduledoc false
  use Crm.Contracts.CustomFields, query: :custom_field_dependencies
  @impl true
  def custom_field_dependencies(%{field_id: id}, %{actor: actor}) do
    if Crm.CustomFields.permits?(actor, "custom_field_dependencies") and
         Crm.CustomFields.Rules.id?(id) do
      with status when not is_nil(status) <- Crm.CustomFields.Dependencies.status(id),
           do: %Row{field_id: id, status: status}
    end
  end
end
