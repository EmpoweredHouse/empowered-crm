defmodule Crm.TrashPeriod do
  @moduledoc """
  Checks the deletion a destroy command belongs to against the current aggregate.
  An ordered manager may still be processing a firing from before a restore.
  """

  @spec permits?(struct(), struct()) :: boolean()
  def permits?(
        %{__meta__: %{actor: actor, occurred_at: at}, expected_deletion_id: expected},
        state
      ) do
    permits?(actor, expected, at, state)
  end

  defp permits?("pm:empty_trash", id, %DateTime{} = at, %{
         deletion_event_id: id,
         deleted_at: %DateTime{} = deleted_at
       })
       when is_binary(id) and id != "" do
    DateTime.compare(at, DateTime.add(deleted_at, 30, :day)) != :lt
  end

  # Dispatch supplies the verified credential label. Contract scenarios name the role.
  defp permits?("actor:" <> subject, id, at, state) when subject != "",
    do: permits?(:member, id, at, state)

  defp permits?(:member, nil, _, _), do: true

  defp permits?(:member, id, _, %{deletion_event_id: id}) when is_binary(id) and id != "",
    do: true

  defp permits?(_, _, _, _), do: false
end
