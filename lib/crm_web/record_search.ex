defmodule CrmWeb.RecordSearch do
  @moduledoc """
  One page of independent, authorized search groups. Keep the search on the server.
  Only a hit present both before and after a fresh search can open a record.
  """

  use CrmWeb, :verified_routes

  alias CrmWeb.RecordQuery
  alias EhosContract.Auth.Session

  @queries %{
    company: "crm.search_companies",
    person: "crm.search_people",
    task: "crm.search_tasks",
    opportunity: "crm.search_opportunities"
  }

  @type kind :: :company | :person | :task | :opportunity
  @type hit :: %{kind: kind(), id: String.t(), label: String.t()}
  @type group :: {:ok, [hit()]} | :empty | :denied | :unavailable
  @type t :: %__MODULE__{
          status: :pending | :ready | :expired | :unavailable,
          groups: %{optional(kind()) => group()}
        }
  @derive {Inspect, only: [:status]}
  defstruct [:ref, :params, :actor, status: :pending, groups: %{}]

  @doc "Start with empty groups and a fresh reference, even for a repeated term."
  @spec new(String.t(), integer()) :: t()
  def new(term, page \\ 1) do
    %__MODULE__{ref: make_ref(), params: %{term: term, page: page}}
  end

  @doc "Load the page as the member in the browser session."
  @spec load(map(), t()) :: t()
  def load(session, search), do: refresh(session, search, :all)

  @doc "Accept a pending request's reply only while its session and access still hold."
  @spec accept(map(), t(), t()) :: t()
  def accept(session, current, reply) do
    if current.status == :pending and current.ref == reply.ref do
      refresh(session, reply, :check)
    else
      refresh(session, current, :check)
    end
  end

  @doc "Retry one kind, reloading all groups when the member's grants changed."
  @spec retry(map(), t(), kind()) :: t()
  def retry(session, search, kind) when is_map_key(@queries, kind),
    do: refresh(session, search, kind)

  def retry(session, search, _unknown), do: refresh(session, search, :check)

  @doc "Replace the search with the returned state even when opening fails."
  @spec open(map(), t(), {kind(), String.t()}) ::
          {t(), {:ok, String.t()} | :stale | :denied | :expired | :unavailable}
  def open(session, search, {kind, id}) do
    current = retry(session, search, kind)
    {current, destination(search, current, kind, id)}
  end

  defp destination(_, %{status: status}, _, _) when status in [:expired, :unavailable],
    do: status

  # A verified path can still name the board or be normalized by the browser.
  defp destination(_, _, :opportunity, "board"), do: :stale
  defp destination(_, _, _, id) when id in ["", ".", ".."], do: :stale

  defp destination(previous, current, kind, id) do
    with {:ok, old} <- previous.groups[kind],
         true <- Enum.any?(old, &(&1.kind == kind and &1.id == id)),
         {:ok, hits} <- current.groups[kind],
         true <- Enum.any?(hits, &(&1.kind == kind and &1.id == id)) do
      {:ok, record_path(kind, id)}
    else
      state when state in [:denied, :unavailable] -> state
      _ -> :stale
    end
  end

  defp record_path(:company, id), do: ~p"/companies/#{id}"
  defp record_path(:person, id), do: ~p"/people/#{id}"
  defp record_path(:task, id), do: ~p"/tasks/#{id}"
  defp record_path(:opportunity, id), do: ~p"/opportunities/#{id}"

  defp refresh(_, %{status: :expired} = search, _), do: search

  defp refresh(session, search, action) do
    case Session.actor(Map.take(session, [Session.session_key()])) do
      {:ok, actor} -> update(search, actor, action)
      {:error, reason} -> clear(search, reason)
    end
  end

  # Never reuse a previous member's search in a different sign-in.
  defp update(%{actor: %{subject: previous}} = search, %{subject: subject}, _)
       when previous != subject,
       do: clear(search, :signed_out)

  defp update(%{actor: nil} = search, _, :check), do: search
  defp update(%{actor: actor} = search, actor, :check), do: search

  defp update(%{status: :ready, actor: actor} = search, actor, kind)
       when is_map_key(@queries, kind),
       do: read(search, actor, [kind])

  defp update(search, actor, _), do: read(%{search | groups: %{}}, actor, Map.keys(@queries))

  defp read(search, actor, kinds) do
    Enum.reduce_while(kinds, %{search | actor: actor, status: :ready}, fn kind, state ->
      case group(actor, kind, search.params) do
        {:session_error, reason} -> {:halt, clear(state, reason)}
        result -> {:cont, %{state | groups: Map.put(state.groups, kind, result)}}
      end
    end)
  end

  defp group(actor, kind, params) do
    case RecordQuery.current().read(actor, Map.fetch!(@queries, kind), params) do
      {:ok, []} ->
        :empty

      {:ok, rows} when is_list(rows) ->
        {:ok, Enum.map(rows, &Map.take(&1, [:kind, :id, :label]))}

      {:error, reason}
      when reason in [:missing_capability, :unscoped_grant, :outside_scope, :not_found] ->
        :denied

      {:error, reason} when reason in [:signed_out, :expired, :ehos_unavailable, :renewal_busy] ->
        {:session_error, reason}

      _ ->
        :unavailable
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] -> :unavailable
  end

  defp clear(search, reason) when reason in [:expired, :signed_out],
    do: %__MODULE__{status: :expired, ref: search.ref}

  defp clear(search, _reason),
    do: %{search | status: :unavailable, groups: %{}}
end
