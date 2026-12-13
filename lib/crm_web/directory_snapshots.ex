defmodule CrmWeb.DirectorySnapshots do
  @moduledoc "Short-lived, node-local directory controls. A reference never changes meaning."
  use GenServer

  @ttl :timer.minutes(30)
  @capacity 2048

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec put(map(), String.t(), struct()) :: String.t()
  def put(session, subject, controls) do
    key = binding_key(session, subject, controls.kind)
    GenServer.call(__MODULE__, {:put, key, controls})
  end

  @spec fetch(map(), String.t(), atom(), String.t()) :: {:ok, struct()} | :invalid
  def fetch(session, subject, kind, ref),
    do: GenServer.call(__MODULE__, {:fetch, binding_key(session, subject, kind), ref})

  defp binding_key(session, subject, kind) do
    token = Map.fetch!(session, EhosContract.Auth.Session.session_key())
    :crypto.hash(:sha256, :erlang.term_to_binary({1, kind, subject, token}))
  end

  @impl true
  def init(_) do
    :timer.send_interval(:timer.minutes(1), :sweep)
    {:ok, {%{}, :queue.new()}}
  end

  @impl true
  def handle_call({:put, key, controls}, _, {entries, queue}) do
    ref = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    expires = now() + @ttl
    entries = Map.put(entries, ref, {key, expires, controls})
    {:reply, ref, prune(entries, :queue.in({expires, ref}, queue))}
  end

  def handle_call({:fetch, key, ref}, _, {entries, _} = state) do
    time = now()

    case entries[ref] do
      {^key, expires, controls} when expires > time -> {:reply, {:ok, controls}, state}
      _ -> {:reply, :invalid, state}
    end
  end

  @impl true
  def handle_info(:sweep, {entries, queue}), do: {:noreply, prune(entries, queue)}

  defp prune(entries, queue) do
    time = now()

    case :queue.out(queue) do
      {{:value, {expires, ref}}, rest} when expires <= time or map_size(entries) > @capacity ->
        prune(Map.delete(entries, ref), rest)

      _ ->
        {entries, queue}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
