defmodule Crm.Attachments.Target do
  @moduledoc """
  Private evidence of the record an attachment named. This proves neither that the
  record exists nor that anyone can see it. Legacy evidence must explain the current
  claim without invoking any projection, including the ones that delete files.
  """

  alias Crm.Attachments.Attachment
  alias Crm.Contracts.Attachments
  alias EhosContract.{Codec, Key, Model}

  @type result :: {:ok, atom(), String.t(), :active | :trash} | :unresolved

  @doc "The sole target field, or NULL for ambiguous or blank evidence."
  @spec column(map()) :: String.t() | nil
  def column(attrs) do
    case Enum.reject(Attachment.targets(), &is_nil(Map.get(attrs, &1))) do
      [field] -> if present?(Map.fetch!(attrs, field)), do: Atom.to_string(field)
      _ -> nil
    end
  end

  @doc "Checks a stored field name without converting arbitrary text to atoms."
  @spec typed(map(), String.t() | nil) :: result()
  def typed(row, column) do
    kind = Enum.find(Attachment.targets(), &(Atom.to_string(&1) == column))
    phase = if row.deleted_at, do: :trash, else: :active

    if kind && present?(row.record_id),
      do: {:ok, kind, row.record_id, phase},
      else: :unresolved
  end

  defp present?(id), do: is_binary(id) and String.trim(id) != ""

  @doc "Checks the exact v1 stream against a legacy row, including its current lifecycle."
  @spec recover(map(), [EhosContract.Event.t()]) :: result()
  def recover(row, [%{type: "crm.attachments.attached"} = first | rest]) do
    stream = Key.stream(:attachment, [row.attachment_id])

    with {:ok, attrs} <- decode(first, :attached, stream, 1, row.attachment_id),
         kind when is_binary(kind) <- column(attrs),
         true <- attrs.file_id == row.file_id and attrs.size == row.size,
         true <- attrs.category == row.category and attrs.content_type == row.content_type,
         {:ok, field, id, _} = result <- typed(row, kind),
         ^id <- Map.fetch!(attrs, field),
         true <- first.occurred_at == row.added_at,
         initial = {attrs.name, nil, first.occurred_at},
         {name, deleted, changed} <- lifecycle(rest, stream, row.attachment_id, initial),
         true <- {name, deleted, changed} == {row.name, row.deleted_at, row.changed_at} do
      result
    else
      _ -> :unresolved
    end
  end

  def recover(_, _), do: :unresolved

  defp lifecycle(events, stream, id, initial) do
    events
    |> Enum.with_index(2)
    |> Enum.reduce_while(initial, fn {event, version}, {name, deleted, _} ->
      with action when is_atom(action) and not is_nil(action) <- action(event.type, deleted),
           {:ok, attrs} <- decode(event, action, stream, version, id) do
        {:cont, advance(action, attrs, name, event.occurred_at)}
      else
        _ -> {:halt, :unresolved}
      end
    end)
  end

  defp action("crm.attachments.renamed", nil), do: :renamed
  defp action("crm.attachments.deleted", nil), do: :deleted
  defp action("crm.attachments.restored", %DateTime{}), do: :restored
  defp action(_, _), do: nil

  defp advance(:renamed, attrs, _, at), do: {attrs.name, nil, at}
  defp advance(:deleted, _, name, at), do: {name, at, at}
  defp advance(:restored, _, name, at), do: {name, nil, at}

  defp decode(
         %{
           contract: "crm.attachments",
           schema_version: 1,
           stream_id: stream,
           stream_version: version,
           payload: %{"attachment_id" => id} = payload,
           occurred_at: %DateTime{}
         },
         action,
         stream,
         version,
         id
       ) do
    {Attachments, declaration} = Model.declaring(Attachments, action)
    known = Enum.map(declaration.fields, &Atom.to_string(&1.name))

    if Map.keys(payload) -- known == [],
      do: Codec.decode(declaration.fields, payload, Codec.values(Crm.Domain)),
      else: :unresolved
  end

  defp decode(_, _, _, _, _), do: :unresolved
end
