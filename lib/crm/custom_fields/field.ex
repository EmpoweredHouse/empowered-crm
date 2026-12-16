defmodule Crm.CustomFields.Field do
  @moduledoc "A stable field identity and its complete, immutable revisions."
  use Crm.Contracts.CustomFields, aggregate: :custom_field
  alias Crm.CustomFields.Rules

  @fields ~w(record_kind key name description field_type constraints read_scope edit_scope version)a

  @impl true
  def define_custom_field(c, s) do
    kind = Rules.kind(c.record_kind)
    type = Rules.type(c.field_type)

    cond do
      s.version != nil or not Rules.id?(c.field_id) ->
        reject(:immutable_field_identity)

      is_nil(kind) or is_nil(type) ->
        reject(:supported_field_kind)

      not c.key_available or not Rules.key?(c.key) ->
        reject(:unique_field_key)

      true ->
        with :ok <- validate(c, type) do
          emit(%Defined{
            field_id: c.field_id,
            record_kind: kind,
            key: c.key,
            name: c.name,
            description: c.description,
            field_type: type,
            constraints: c.constraints,
            read_scope: c.read_scope,
            edit_scope: c.edit_scope,
            version: 1
          })
        end
    end
  end

  @impl true
  def revise_custom_field(c, s) do
    with :ok <- current(c, s), :ok <- validate(c, s.field_type) do
      if Rules.compatible?(s.field_type, s.constraints, c.constraints) do
        emit(%Revised{
          field_id: c.field_id,
          record_kind: s.record_kind,
          key: s.key,
          name: c.name,
          description: c.description,
          field_type: s.field_type,
          constraints: c.constraints,
          read_scope: c.read_scope,
          edit_scope: c.edit_scope,
          version: s.version + 1
        })
      else
        reject(:compatible_field_revision)
      end
    end
  end

  @impl true
  def archive_custom_field(c, s) do
    with :ok <- current(c, s) do
      if c.dependencies_clear do
        emit(%Archived{
          field_id: c.field_id,
          record_kind: s.record_kind,
          key: s.key,
          name: s.name,
          description: s.description,
          field_type: s.field_type,
          constraints: s.constraints,
          read_scope: s.read_scope,
          edit_scope: s.edit_scope,
          version: s.version + 1
        })
      else
        reject(:no_unresolved_field_dependencies)
      end
    end
  end

  defp current(%{expected_version: v}, %{version: v}), do: :ok
  defp current(_, _), do: reject(:current_field_version)

  defp validate(c, type) do
    cond do
      not c.name_available or not Rules.label?(c.name) ->
        reject(:unique_field_name)

      c.read_scope != "explicit_grants" or c.edit_scope != "explicit_grants" ->
        reject(:permitted_field_access)

      not Rules.valid?(type, c.constraints) or byte_size(c.description || "") > 1024 ->
        reject(:valid_field_constraints)

      true ->
        :ok
    end
  end

  @impl true
  def evolve(s, e), do: struct!(s, Map.take(e, @fields))
end
