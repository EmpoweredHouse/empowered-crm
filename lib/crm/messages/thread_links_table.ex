defmodule Crm.Messages.ThreadLinksTable do
  @moduledoc "The read model `thread_links`: the records members linked each thread to by hand."

  use Crm.Contracts.Messages, read_model: :thread_links

  alias Crm.{Links, ReadModels}

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Messages,
      read_model: :thread_links,
      table: "thread_links",
      key: :message_thread_id,
      columns: &%{record_ids: Links.ids(&1)}
    }

  @impl true
  def linked(%Linked{message_thread_id: id} = event) do
    row = ReadModels.get(table(), id) || Map.put(Links.none(), :message_thread_id, id)
    ReadModels.put(table(), Links.change(row, event, :add))
  end

  @impl true
  def unlinked(%Unlinked{message_thread_id: id} = event),
    do: ReadModels.update(table(), id, &Links.change(&1, event, :remove))

  @impl true
  def reset, do: ReadModels.reset(table())
end
