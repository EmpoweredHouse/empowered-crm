defmodule Crm.WorkspaceViews.View do
  @moduledoc "The active revision is checked on the aggregate stream before append."
  use Crm.Contracts.WorkspaceDirectoryViews, aggregate: :workspace_directory_view

  @impl true
  def publish_workspace_view(command, _) do
    cond do
      not Crm.WorkspaceViews.Definition.safe?(command.definition) ->
        reject(:workspace_view_definition_is_safe)

      not command.definition_available ->
        reject(:workspace_view_definition_is_available)

      true ->
        emit(%WorkspaceViewPublished{
          workspace_view_id: command.workspace_view_id,
          author_id: command.author_id,
          kind: command.kind,
          revision: 1,
          definition: command.definition
        })
    end
  end

  @impl true
  def revise_workspace_view(command, state) do
    cond do
      command.expected_revision != state.revision ->
        reject(:workspace_view_revision_is_current)

      not Crm.WorkspaceViews.Definition.safe?(command.definition) ->
        reject(:workspace_view_definition_is_safe)

      not command.definition_available ->
        reject(:workspace_view_definition_is_available)

      true ->
        emit(%WorkspaceViewRevised{
          workspace_view_id: command.workspace_view_id,
          author_id: state.author_id,
          kind: state.kind,
          revision: state.revision + 1,
          definition: command.definition
        })
    end
  end

  @impl true
  def withdraw_workspace_view(
        %{expected_revision: revision} = command,
        %{revision: revision} = state
      ),
      do:
        emit(%WorkspaceViewWithdrawn{
          workspace_view_id: command.workspace_view_id,
          author_id: state.author_id,
          kind: state.kind,
          revision: revision + 1
        })

  def withdraw_workspace_view(_, _), do: reject(:workspace_view_revision_is_current)

  @impl true
  def evolve(state, event),
    do: %{state | author_id: event.author_id, kind: event.kind, revision: event.revision}
end
