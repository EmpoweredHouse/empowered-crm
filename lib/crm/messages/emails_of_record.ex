defmodule Crm.Messages.EmailsOfRecord do
  @moduledoc """
  The emails of a company, a person or an opportunity, newest first: those naming the record's
  people, and those of threads a member linked to it (`Crm.Communication`), each as much as its
  account's visibility lets the asking member see.
  """

  use Crm.Contracts.Messages, query: :emails_of_record

  import Ecto.Query

  alias Crm.{Communication, ReadModels}
  alias Crm.Messages.EmailsTable
  alias Crm.Communication.ImportHistory

  @impl true
  def emails_of_record(%EmailsOfRecord{record_id: id}, ctx) do
    visible(id, ctx[:actor])
  end

  @doc "Current visible mail, including manually linked threads, for record and timeline reads."
  @spec visible(String.t(), EhosContract.Actor.t() | nil) :: [struct()]
  def visible(id, actor), do: Communication.snapshot(fn -> for_record(id, actor) end)

  defp for_record(id, actor) do
    people = Communication.people_of(id)

    linked =
      from(t in "thread_links",
        where: fragment("? = ANY(?)", ^id, t.record_ids),
        select: t.message_thread_id
      )

    rows =
      ReadModels.rows(
        EmailsTable.table(),
        from(r in "emails",
          where:
            fragment("? && ?::text[]", r.person_ids, ^people) or
              r.message_thread_id in subquery(linked),
          order_by: [desc: r.received_at, asc: r.message_id]
        ),
        Row
      )

    items = for {row, level, nil} <- ImportHistory.verified(rows, :mail, actor), do: {row, level}

    for {row, level} <- Communication.surviving(items, :sender_id) do
      case level do
        :everything -> row
        :subject -> %{row | text: nil}
        :metadata -> %{row | subject: nil, text: nil}
      end
    end
  end
end
