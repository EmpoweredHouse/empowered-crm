defmodule Crm.Calendar.MeetingsOfRecord do
  @moduledoc """
  The meetings of a company, a person or an opportunity, latest first, none cancelled: those
  naming the record's people, and those a member linked to it (`Crm.Communication`), each as much
  as its account's visibility lets the asking member see.
  """

  use Crm.Contracts.Calendar, query: :meetings_of_record

  import Ecto.Query

  alias Crm.Calendar.MeetingsTable
  alias Crm.{Communication, ReadModels}

  @impl true
  def meetings_of_record(%MeetingsOfRecord{record_id: id}, ctx) do
    people = Communication.people_of(id)

    rows =
      ReadModels.rows(
        MeetingsTable.table(),
        from(r in "meetings",
          where:
            not r.canceled and
              (fragment("? && ?::text[]", r.person_ids, ^people) or
                 fragment("? = ANY(?)", ^id, r.record_ids)),
          order_by: [desc_nulls_last: r.starts_at, asc: r.calendar_event_id]
        ),
        Row
      )

    accounts = Communication.accounts(Enum.map(rows, & &1.connected_account_id))

    for row <- rows do
      case Communication.seen(accounts[row.connected_account_id], :calendar, ctx[:actor]) do
        :everything ->
          row

        _metadata ->
          %{row | title: nil, description: nil, location: nil, conference_link: nil}
      end
    end
  end
end
