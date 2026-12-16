defmodule Crm.Import.Streams do
  @moduledoc "Complete ordered streams for a batch of import references in the caller's snapshot."
  import Ecto.Query
  alias EhosContract.Event

  @spec read([String.t()]) :: map()
  def read(keys) do
    keys
    |> Enum.uniq()
    |> Enum.chunk_every(100)
    |> Enum.flat_map(fn batch ->
      Crm.Repo.all(from(e in Event, where: e.stream_id in ^batch, order_by: e.stream_version),
        log: false
      )
    end)
    |> Enum.group_by(& &1.stream_id)
  end
end
