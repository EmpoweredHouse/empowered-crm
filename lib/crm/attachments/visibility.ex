defmodule Crm.Attachments.Visibility do
  @moduledoc """
  File queries already require their respective EHOS grants. Verify the claim
  before reading its metadata and additionally require full meeting access.
  """

  alias Crm.Attachments.AttachmentsTable
  alias Crm.Calendar.MeetingsOfRecord
  alias EhosContract.Actor

  @spec visible([String.t()], Actor.t() | nil) :: [String.t()]
  def visible(ids, actor) do
    targets =
      for id <- ids,
          {:ok, kind, record, _} <- [AttachmentsTable.target(id)],
          do: {id, kind, record}

    meetings = for {_, :calendar_event_id, record} <- targets, uniq: true, do: record
    access = if meetings == [], do: %{}, else: MeetingsOfRecord.access(meetings, actor)

    for {id, kind, record} <- targets,
        kind != :calendar_event_id or access[record] == :everything,
        do: id
  end

  @doc "Restrict authorized rows to the exact kind and ID the panel is showing."
  @spec on_target([struct()], {atom(), String.t()}) :: [struct()]
  def on_target(rows, {kind, record}) do
    for row <- rows,
        {:ok, ^kind, ^record, _} <- [AttachmentsTable.target(row.attachment_id)],
        do: row
  end
end
