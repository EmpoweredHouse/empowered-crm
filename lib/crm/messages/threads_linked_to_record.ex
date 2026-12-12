defmodule Crm.Messages.ThreadsLinkedToRecord do
  @moduledoc "The threads members linked to a company, a person or an opportunity by hand."

  use Crm.Contracts.Messages, query: :threads_linked_to_record

  import Ecto.Query

  alias Crm.Messages.ThreadLinksTable
  alias Crm.Communication.ImportHistory
  alias Crm.Accounts.RetainedHistory
  alias Crm.Communication
  alias Crm.ReadModels

  @impl true
  def threads_linked_to_record(%ThreadsLinkedToRecord{record_id: id}, ctx) do
    visible(id, ctx[:actor])
  end

  @doc "Manual links with both grants and at least one independently visible message."
  @spec visible(String.t(), EhosContract.Actor.t() | nil) :: [struct()]
  def visible(id, actor) do
    if RetainedHistory.threads?(actor) do
      Communication.snapshot(fn -> for_record(id, actor) end)
    else
      []
    end
  end

  defp for_record(id, actor) do
    links =
      ReadModels.rows(
        ThreadLinksTable.table(),
        from(r in "thread_links",
          where: fragment("? = ANY(?)", ^id, r.record_ids),
          order_by: r.message_thread_id
        ),
        Row
      )

    threads = visible_threads(Enum.map(links, & &1.message_thread_id), actor)
    Enum.filter(links, &MapSet.member?(threads, &1.message_thread_id))
  end

  # Only the mail belonging to these manual links, without loading projected bodies.
  defp visible_threads([], _actor), do: MapSet.new()

  defp visible_threads(ids, actor) do
    rows =
      from(r in "emails",
        where: r.message_thread_id in ^ids,
        select: %{
          message_id: r.message_id,
          message_thread_id: r.message_thread_id,
          connected_account_id: r.connected_account_id,
          sender_id: fragment("?->>'sender_id'", r.data)
        }
      )
      |> ReadModels.repo().all()

    for {row, _, nil} <- ImportHistory.verified(rows, :mail, actor),
        into: MapSet.new(),
        do: row.message_thread_id
  end
end
