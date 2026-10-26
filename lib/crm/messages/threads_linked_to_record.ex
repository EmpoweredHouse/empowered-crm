defmodule Crm.Messages.ThreadsLinkedToRecord do
  @moduledoc "The threads members linked to a company, a person or an opportunity by hand."

  use Crm.Contracts.Messages, query: :threads_linked_to_record

  import Ecto.Query

  alias Crm.Messages.ThreadLinksTable
  alias Crm.ReadModels

  @impl true
  def threads_linked_to_record(%ThreadsLinkedToRecord{record_id: id}, _ctx) do
    ReadModels.rows(
      ThreadLinksTable.table(),
      from(r in "thread_links",
        where: fragment("? = ANY(?)", ^id, r.record_ids),
        order_by: r.message_thread_id
      ),
      Row
    )
  end
end
