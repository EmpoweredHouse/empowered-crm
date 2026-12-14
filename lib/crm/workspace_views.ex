defmodule Crm.WorkspaceViews do
  @moduledoc "Only the current revision, sealed under its author's subject key."
  use Crm.Contracts.WorkspaceDirectoryViews, read_model: :workspace_views
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias Crm.WorkspaceViews.Definition
  alias EhosContract.Personal
  @table "workspace_views"
  @context "crm.workspace_views"

  @impl true
  def workspace_view_published(event), do: project(event)
  @impl true
  def workspace_view_revised(event), do: project(event)
  @impl true
  def workspace_view_withdrawn(event), do: remove(event.workspace_view_id)

  defp project(%{definition: %EhosContract.Erased{}} = event), do: remove(event.workspace_view_id)

  defp project(event) do
    subject = {:workspace_member, event.author_id}
    prepared = Personal.prepare(repo(), [subject])
    {:ok, keys} = Personal.for_writing(repo(), prepared)
    sealed = Personal.sealer(keys, @context).(path(event), subject, event.definition)

    row = %{
      workspace_view_id: event.workspace_view_id,
      author_id: event.author_id,
      kind: to_string(event.kind),
      revision: event.revision,
      sealed: sealed,
      changed_at: event.__meta__.occurred_at
    }

    repo().insert_all(@table, [row],
      on_conflict: {:replace, [:revision, :sealed, :changed_at]},
      conflict_target: [:workspace_view_id]
    )

    :ok
  end

  defp path(row), do: "#{row.workspace_view_id}.#{row.kind}.#{row.revision}"

  defp remove(id) do
    repo().delete_all(from v in @table, where: v.workspace_view_id == ^id)
    :ok
  end

  @impl true
  def forget(:workspace_member, id) do
    repo().delete_all(from v in @table, where: v.author_id == ^id)
    :ok
  end

  @impl true
  def reset do
    repo().delete_all(@table)
    :ok
  end

  @doc "Under the append lock, reconcile every live stream with its sealed current revision."
  @spec clear?(String.t()) :: boolean()
  def clear?(id), do: reference("custom:" <> id) == :clear

  def reference(column) do
    behind =
      from s in EhosContract.SubscriptionRecord,
        where:
          s.name == "crm.workspace_directory_views:read_model:workspace_views" and
            s.status != "running"

    if repo().exists?(behind), do: :unverifiable, else: complete?(column)
  end

  defp complete?(id) do
    latest =
      from e in EhosContract.Event,
        where: e.contract == "crm.workspace_directory_views",
        distinct: e.stream_id,
        order_by: [asc: e.stream_id, desc: e.position],
        select: e.payload

    rows = repo().all(current(), log: false, telemetry_event: nil)
    events = repo().all(latest, log: false, telemetry_event: nil)
    subjects = Enum.map(events, &{:workspace_member, Map.fetch!(&1, "author_id")}) |> Enum.uniq()
    # A missing key alone is not evidence that the author was erased.
    authors = Enum.map(subjects, &elem(&1, 1))

    erased =
      repo().all(
        from(e in "ehos_contract_erasures",
          where: e.subject_type == "workspace_member" and e.subject_id in ^authors,
          select: e.subject_id
        ),
        log: false,
        telemetry_event: nil
      )
      |> MapSet.new()

    expected =
      for %{"definition" => _} = e <- events,
          not MapSet.member?(erased, e["author_id"]),
          into: %{},
          do: {e["workspace_view_id"], {e["author_id"], e["kind"], e["revision"]}}

    actual = Map.new(rows, &{&1.workspace_view_id, {&1.author_id, &1.kind, &1.revision}})
    if expected == actual, do: references(rows, id), else: :unverifiable
  end

  defp references(rows, column) do
    Enum.chunk_every(rows, 100)
    |> Enum.reduce_while(:clear, fn batch, status ->
      keys =
        Personal.for_reading(
          repo(),
          Enum.uniq(Enum.map(batch, &{:workspace_member, &1.author_id}))
        )

      open = Personal.opener(keys, @context)

      result =
        Enum.reduce_while(batch, status, fn row, acc ->
          with {:ok, json} <- unseal(row, open), true <- Definition.safe?(json) do
            {:cont, if(column in Jason.decode!(json)["columns"], do: :referenced, else: acc)}
          else
            _ -> {:halt, :unverifiable}
          end
        end)

      if result == :unverifiable, do: {:halt, result}, else: {:cont, result}
    end)
  rescue
    _ -> :unverifiable
  end

  defp current do
    behind =
      from s in EhosContract.SubscriptionRecord,
        where:
          s.name == "crm.workspace_directory_views:read_model:workspace_views" and
            s.status in ^EhosContract.SubscriptionRecord.behind(),
        select: 1

    from v in @table,
      where: not exists(subquery(behind)),
      select: map(v, [:workspace_view_id, :author_id, :kind, :revision, :sealed, :changed_at])
  end

  @doc "Author-only mutation targets, including unreadable definitions. No stored fields are opened."
  @spec targets(struct(), atom(), pos_integer()) :: [map()]
  def targets(%EhosContract.Actor{kind: :credential} = actor, kind, page) when page in 1..1000 do
    if mutation_access?(actor, kind) do
      repo().all(
        from v in owned(actor, kind),
          order_by: v.workspace_view_id,
          offset: ^((page - 1) * 10),
          limit: 10
      )
    else
      []
    end
  end

  @spec target?(struct(), atom(), map()) :: boolean()
  def target?(%EhosContract.Actor{kind: :credential} = actor, kind, %{
        workspace_view_id: id,
        expected_revision: rev
      }) do
    mutation_access?(actor, kind) and
      repo().exists?(
        from v in owned(actor, kind), where: v.workspace_view_id == ^id and v.revision == ^rev
      )
  end

  defp owned(actor, kind) do
    from v in exclude(current(), :select),
      where: v.author_id == ^actor.subject and v.kind == ^to_string(kind),
      select: %{workspace_view_id: v.workspace_view_id, revision: v.revision}
  end

  defp mutation_access?(actor, kind) do
    Enum.any?(
      ~w(crm.revise_workspace_view crm.withdraw_workspace_view),
      &Crm.Authorizer.permits?(
        actor,
        Crm.Contracts.WorkspaceDirectoryViews,
        "workspace_view_id",
        [&1],
        :command
      )
    ) and Definition.directory?(actor, kind)
  end

  @spec kind(String.t()) :: atom() | nil
  def kind(id) do
    repo().one(
      from v in exclude(current(), :select), where: v.workspace_view_id == ^id, select: v.kind
    )
    |> directory()
  end

  defp directory("company"), do: :company
  defp directory("person"), do: :person
  defp directory(_), do: nil

  @spec find(struct(), String.t()) :: Row.t() | nil
  def find(actor, id) do
    with %{kind: kind} = row <- repo().one(from v in current(), where: v.workspace_view_id == ^id),
         %{} = options <- Definition.options(actor, directory(kind)),
         [view] <- readable([row], options) do
      view
    else
      _ -> nil
    end
  end

  @spec list(struct(), map()) :: [Row.t()]
  def list(actor, %{kind: kind, page: page, page_size: size})
      when page in 1..1000 and size in 1..100 do
    if options = Definition.options(actor, kind) do
      Stream.resource(fn -> "" end, &batch(&1, kind, options), fn _ -> :ok end)
      |> Stream.drop((page - 1) * size)
      |> Enum.take(size)
    else
      []
    end
  end

  def list(_, _), do: []

  # A page counts permitted definitions only. Advance by the last stored ID
  # even when an entire batch depends on fields this viewer cannot use.
  defp batch(after_id, kind, options) do
    query =
      from v in current(),
        where: v.kind == ^to_string(kind) and v.workspace_view_id > ^after_id,
        order_by: v.workspace_view_id,
        limit: 100

    case repo().all(query) do
      [] -> {:halt, nil}
      rows -> {readable(rows, options), List.last(rows).workspace_view_id}
    end
  end

  # Opening the keys can overlap withdrawal, erasure or a new revision.
  defp readable(rows, options) do
    subjects = Enum.uniq(Enum.map(rows, &{:workspace_member, &1.author_id}))
    keys = Personal.for_reading(repo(), subjects)
    open = Personal.opener(keys, @context)
    ids = Enum.map(rows, & &1.workspace_view_id)

    revisions =
      repo().all(
        from v in exclude(current(), :select),
          where: v.workspace_view_id in ^ids,
          select: {v.workspace_view_id, v.revision}
      )
      |> Map.new()

    for row <- rows,
        revisions[row.workspace_view_id] == row.revision,
        {:ok, definition} <- [unseal(row, open)],
        Definition.valid?(definition, options) do
      struct!(
        Row,
        row
        |> Map.delete(:sealed)
        |> Map.merge(%{
          kind: directory(row.kind),
          definition: definition,
          changed_at: DateTime.from_naive!(row.changed_at, "Etc/UTC")
        })
      )
    end
  end

  defp unseal(row, open) do
    open.(path(row), {:workspace_member, row.author_id}, row.sealed)
  rescue
    ArgumentError -> :error
  end
end

defmodule Crm.WorkspaceViews.List do
  @moduledoc false
  use Crm.Contracts.WorkspaceDirectoryViews, query: :list_workspace_views
  @impl true
  def list_workspace_views(params, %{actor: %EhosContract.Actor{kind: :credential} = actor}),
    do: Crm.WorkspaceViews.list(actor, params)

  def list_workspace_views(_, _), do: []
end

defmodule Crm.WorkspaceViews.Find do
  @moduledoc false
  use Crm.Contracts.WorkspaceDirectoryViews, query: :find_workspace_view
  @impl true
  def find_workspace_view(params, %{actor: %EhosContract.Actor{kind: :credential} = actor}),
    do: Crm.WorkspaceViews.find(actor, params.workspace_view_id)

  def find_workspace_view(_, _), do: nil
end
