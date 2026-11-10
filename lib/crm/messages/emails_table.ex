defmodule Crm.Messages.EmailsTable do
  @moduledoc """
  The read model `emails`: one row per imported email, with its participants, and beside it the
  people they were matched to and every correspondent it names, for the queries and for erasure.
  """

  use Crm.Contracts.Messages, read_model: :emails

  import Ecto.Query

  alias Crm.ReadModels

  @fields [
    :message_id,
    :message_thread_id,
    :connected_account_id,
    :direction,
    :sender_id,
    :subject,
    :text,
    :received_at,
    :participants
  ]

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Messages,
      read_model: :emails,
      table: "emails",
      key: :message_id,
      columns: &columns/1
    }

  defp columns(row),
    do: %{
      message_thread_id: row.message_thread_id,
      connected_account_id: row.connected_account_id,
      received_at: row.received_at,
      person_ids:
        row.participants |> Enum.map(&Map.get(&1, :person_id)) |> Enum.reject(&is_nil/1),
      correspondent_ids:
        Enum.uniq([row.sender_id | Enum.map(row.participants, & &1.correspondent_id)])
    }

  @impl true
  def email_imported(%EmailImported{} = event),
    do: ReadModels.put(table(), ReadModels.take(event, @fields))

  @impl true
  def forget(:correspondent, id) do
    for message <-
          ReadModels.repo().all(
            from(r in "emails",
              where: fragment("? = ANY(?)", ^id, r.correspondent_ids),
              select: r.message_id
            )
          ) do
      ReadModels.update(table(), message, &without(&1, id))
    end

    :ok
  end

  defp without(row, id) do
    row = if row.sender_id == id, do: %{row | subject: nil, text: nil}, else: row

    participants =
      for participant <- row.participants do
        if participant.correspondent_id == id,
          do: %{participant | handle: nil, display_name: nil},
          else: participant
      end

    %{row | participants: participants}
  end

  @impl true
  def reset, do: ReadModels.reset(table())
end
