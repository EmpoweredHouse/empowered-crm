defmodule CrmWeb.DirectorySnapshots do
  @moduledoc "Short-lived, node-local directory controls. A reference never changes meaning."
  use GenServer

  @ttl :timer.minutes(30)
  @capacity 2048
  @per_directory 128

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec put(map(), String.t(), struct()) :: String.t()
  def put(session, subject, controls) do
    store(session, subject, controls.kind, controls)
  end

  @spec anchor(map(), map()) :: String.t()
  def anchor(a, position), do: store(a.session, a.actor.subject, {:anchor, a.kind}, position)

  @spec position(map(), String.t(), String.t()) :: {:ok, map()} | :invalid
  def position(a, view, ref) do
    with {:ok, %{view: ^view, revision: revision} = position} <-
           retrieve(a.session, a.actor.subject, {:anchor, a.kind}, ref),
         true <- revision == a.saved.revision do
      {:ok, position}
    else
      _ -> :invalid
    end
  end

  defp store(session, subject, kind, controls) do
    key = binding_key(session, subject, kind)
    # Keep decrypted filters out of the long-lived process, including its crash reports.
    token =
      Phoenix.Token.encrypt(CrmWeb.Endpoint, "directory-snapshot", {key, controls},
        max_age: div(@ttl, 1000)
      )

    GenServer.call(__MODULE__, {:put, key, token})
  end

  @spec fetch(map(), String.t(), atom(), String.t()) :: {:ok, struct()} | :invalid
  def fetch(session, subject, kind, ref) do
    with {:ok, c} <- retrieve(session, subject, kind, ref),
         true <- current?(subject, kind, c.revision) do
      {:ok, c}
    else
      _ -> :invalid
    end
  end

  defp retrieve(session, subject, kind, ref) do
    key = binding_key(session, subject, kind)

    with {:ok, token} <- GenServer.call(__MODULE__, {:fetch, key, ref}),
         {:ok, {^key, c}} <- Phoenix.Token.decrypt(CrmWeb.Endpoint, "directory-snapshot", token) do
      {:ok, c}
    else
      _ -> :invalid
    end
  end

  defp current?(subject, _, nil), do: Crm.DirectoryViews.active?(subject)
  defp current?(subject, kind, revision), do: Crm.DirectoryViews.current?(subject, kind, revision)

  defp binding_key(session, subject, kind) do
    token = Map.fetch!(session, EhosContract.Auth.Session.session_key())
    :crypto.hash(:sha256, :erlang.term_to_binary({1, kind, subject, token}))
  end

  @impl true
  def init(_) do
    :timer.send_interval(:timer.minutes(1), :sweep)
    {:ok, {%{}, :queue.new(), %{}}}
  end

  @impl true
  def handle_call({:put, key, controls}, _, {entries, queue, directories}) do
    ref = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    expires = now() + @ttl
    entry = {expires, ref}
    entries = Map.put(entries, ref, {key, expires, controls})
    recent = Map.get(directories, key, [])
    {keys, overflow} = Enum.split([entry | recent], @per_directory)
    state = {entries, :queue.in(entry, queue), Map.put(directories, key, keys)}
    {:reply, ref, prune(trim(state, overflow))}
  end

  def handle_call({:fetch, key, ref}, _, {entries, _, _} = state) do
    time = now()

    case entries[ref] do
      {^key, expires, controls} when expires > time -> {:reply, {:ok, controls}, state}
      _ -> {:reply, :invalid, state}
    end
  end

  @impl true
  def handle_info(:sweep, state), do: {:noreply, prune(state)}

  defp trim(state, []), do: state

  defp trim({entries, queue, directories}, [{_, ref} = oldest]) do
    {Map.delete(entries, ref), :queue.delete(oldest, queue), directories}
  end

  defp prune({entries, queue, directories} = state) do
    time = now()

    case :queue.out(queue) do
      {{:value, {expires, ref} = entry}, rest}
      when expires <= time or map_size(entries) > @capacity ->
        {{key, _, _}, remaining} = Map.pop!(entries, ref)
        recent = List.delete(Map.fetch!(directories, key), entry)

        updated =
          if recent == [],
            do: Map.delete(directories, key),
            else: Map.put(directories, key, recent)

        prune({remaining, rest, updated})

      _ ->
        state
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
