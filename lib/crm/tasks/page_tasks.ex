defmodule Crm.Tasks.PageTasks do
  @moduledoc "One authorized task selection for the list and board."
  use Crm.Contracts.Tasks, query: :page_tasks

  alias Crm.Tasks.{Deadline, PageAccess, TaskPage}

  @impl true
  def page_tasks(params, %{actor: actor}) do
    with true <- Crm.Authorizer.task_page?(actor),
         {:ok, options} <- prepare(params) do
      Crm.ReadModels.consistent(fn ->
        window = Deadline.window(EhosContract.Clock.now())
        TaskPage.read(options, actor.subject, window, PageAccess.decision(actor))
      end)
    else
      _ -> nil
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> nil
  catch
    :exit, _ -> nil
  end

  defp prepare(params) do
    p = %{
      view: params.view || :all,
      sort: params.sort || :due,
      dir: params.dir || :asc,
      page: params.page || 1,
      page_size: params.page_size || 25,
      q: params.q || "",
      status: params.status,
      trash: params.in_trash == true
    }

    if p.page in 1..1000 and p.page_size in 1..100 and byte_size(p.q) <= 128 and
         String.valid?(p.q) and not String.contains?(p.q, <<0>>), do: {:ok, p}, else: :invalid
  end
end

defmodule Crm.Tasks.TaskPage do
  @moduledoc "Bounded counts and rows from the task projection on the same snapshot."
  use Crm.Contracts.Tasks, read_model: :task_page
  import Ecto.Query
  alias Crm.ReadModels

  @views [:all, :mine, :unassigned, :overdue, :done]
  @groups ~w(overdue today next_seven_days later undated done)
  @statuses ~w(todo in_progress done)

  @spec read(map(), String.t(), map(), Ecto.Query.DynamicExpr.t()) :: struct() | nil
  def read(p, subject, window, access) do
    names =
      ~w(crm.tasks:read_model:tasks crm.companies:read_model:companies crm.people:read_model:people crm.opportunities:read_model:opportunities)

    # Inline delivery precedes registration in manual mode. Once registered,
    # require the complete set on the same snapshot as the tasks.
    states =
      ReadModels.repo().all(
        from s in EhosContract.SubscriptionRecord,
          where: s.name in ^names,
          select: {s.mode, s.status}
      )

    if (states == [] and EhosContract.Config.fetch!(:subscriptions) == :manual) or
         (length(states) == length(names) and Enum.all?(states, &(&1 == {"inline", "running"}))) do
      snapshot(p, subject, window, access)
    end
  end

  defp snapshot(p, subject, window, access) do
    rows = selection(p, subject, window, access)
    buckets = counts(rows)

    unless Enum.any?(buckets, &(&1.access == "unavailable")) do
      selected = Enum.filter(buckets, &(&1.deleted == p.trash and Map.fetch!(&1, p.view)))
      totals = totals(buckets, selected)
      {items, restricted} = items(rows, p)

      struct!(
        Row,
        Map.merge(totals, %{
          items: items,
          restricted_items: restricted,
          page: p.page,
          page_size: p.page_size,
          as_of: window.now
        })
      )
    end
  end

  defp selection(p, subject, w, decision) do
    # Keep Postgres from inlining every linked-record check into each use of access.
    base =
      from t in "tasks",
        where: not t.deleted or ^p.trash,
        offset: 0,
        select:
          ^%{
            access: decision,
            id: dynamic([t], t.task_id),
            deleted: dynamic([t], t.deleted),
            status: dynamic([t], t.status),
            assignee: dynamic([t], t.assignee_id),
            data: dynamic([t], t.data),
            due: dynamic([t], t.due_at)
          }

    filtered =
      from t in subquery(base),
        select: %{
          id: t.id,
          deleted: t.deleted,
          status: t.status,
          assignee: t.assignee,
          data: t.data,
          access:
            fragment(
              """
              CASE WHEN ? = 'readable' THEN 'readable'
                WHEN ? = 'restricted' AND ? = ? AND NOT ? AND ? THEN 'restricted'
                WHEN ? IN ('restricted','hidden') THEN 'hidden' ELSE 'unavailable' END
              """,
              t.access,
              t.access,
              t.assignee,
              ^subject,
              t.deleted,
              ^(p.q == "" and is_nil(p.status)),
              t.access
            ),
          mine: coalesce(t.assignee == ^subject, false),
          deadline:
            fragment(
              """
               CASE WHEN ?->>'due_kind' = 'calendar_day'
                 THEN ((?::date + 1)::timestamp AT TIME ZONE 'Europe/Warsaw') AT TIME ZONE 'UTC'
                 ELSE ? END
              """,
              t.data,
              t.due,
              t.due
            ),
          bucket:
            fragment(
              """
                CASE WHEN ? = 'done' THEN 'done' WHEN ? IS NULL THEN 'undated'
                  WHEN ?->>'due_kind' = 'calendar_day' THEN
                    CASE WHEN ?::date < ?::date THEN 'overdue' WHEN ?::date = ?::date THEN 'today'
                         WHEN ?::date <= ?::date + 7 THEN 'next_seven_days' ELSE 'later' END
                  WHEN ? < ?::timestamp THEN 'overdue' WHEN ? < ?::timestamp THEN 'today'
                  WHEN ? < ?::timestamp THEN 'next_seven_days' ELSE 'later' END
              """,
              t.status,
              t.due,
              t.data,
              t.due,
              ^w.today,
              t.due,
              ^w.today,
              t.due,
              ^w.today,
              t.due,
              ^w.now,
              t.due,
              ^w.tomorrow,
              t.due,
              ^w.later
            )
        }

    matches = matches(p)

    from t in subquery(filtered),
      where:
        ^dynamic(
          [t],
          t.access == "unavailable" or t.access == "restricted" or
            (t.access == "readable" and ^matches)
        ),
      select: %{
        id: t.id,
        data: t.data,
        access: t.access,
        deleted: t.deleted,
        deadline: t.deadline,
        assignee: t.assignee,
        status: t.status,
        bucket: t.bucket,
        all: t.access == "readable",
        mine: t.mine,
        unassigned: is_nil(t.assignee),
        overdue: t.bucket == "overdue",
        done: t.access == "readable" and t.status == "done"
      }
  end

  defp matches(p) do
    status =
      if p.status, do: dynamic([t], t.status == ^Atom.to_string(p.status)), else: dynamic(true)

    if p.q == "" do
      status
    else
      dynamic(
        [t],
        ^status and
          fragment(
            """
              (strpos(lower((?->>'title') COLLATE "und-x-icu"), lower(?::text COLLATE "und-x-icu")) > 0
               OR strpos(lower((?#>>'{body,markdown}') COLLATE "und-x-icu"), lower(?::text COLLATE "und-x-icu")) > 0)
            """,
            t.data,
            ^p.q,
            t.data,
            ^p.q
          )
      )
    end
  end

  # Only finite categories cross the database boundary, regardless of record count.
  defp counts(rows) do
    keys = @views ++ [:access, :deleted, :bucket, :status]

    query =
      from t in subquery(rows),
        group_by: ^keys,
        select: map(t, ^keys),
        select_merge: %{n: count()}

    ReadModels.repo().all(query, log: false)
  end

  defp totals(buckets, selected) do
    readable = Enum.filter(selected, & &1.all)

    tabs =
      for view <- @views,
          into: %{},
          do: {:"#{view}_count", sum(buckets, &(not &1.deleted and Map.fetch!(&1, view)))}

    due =
      for group <- @groups,
          into: %{},
          do: {:"due_#{group}_count", sum(readable, &(&1.bucket == group))}

    status =
      for s <- @statuses, into: %{}, do: {:"status_#{s}_count", sum(readable, &(&1.status == s))}

    tabs
    |> Map.merge(due)
    |> Map.merge(status)
    |> Map.merge(%{
      total: sum(selected, fn _ -> true end),
      restricted_count: sum(selected, &(&1.access == "restricted"))
    })
  end

  defp sum(rows, predicate), do: rows |> Enum.filter(predicate) |> Enum.sum_by(& &1.n)

  defp items(rows, p) do
    order = order(p)

    query =
      from t in subquery(rows),
        where: t.deleted == ^p.trash and field(t, ^p.view),
        order_by: [
          asc: t.access,
          asc:
            fragment(
              """
                CASE WHEN ? = 'restricted' THEN 6 WHEN ? = 'overdue' THEN 0 WHEN ? = 'today' THEN 1
                WHEN ? = 'next_seven_days' THEN 2 WHEN ? = 'later' THEN 3 WHEN ? = 'undated' THEN 4 ELSE 5 END
              """,
              t.access,
              t.bucket,
              t.bucket,
              t.bucket,
              t.bucket,
              t.bucket
            )
        ],
        order_by: ^order,
        order_by: [
          asc_nulls_last: fragment("CASE WHEN ? = 'restricted' THEN ? END", t.access, t.deadline),
          asc: t.id
        ],
        offset: ^((p.page - 1) * p.page_size),
        limit: ^p.page_size,
        select:
          {t.access, fragment("CASE WHEN ? = 'readable' THEN ? END", t.access, t.bucket),
           fragment("CASE WHEN ? = 'readable' THEN ?->>'task_id' END", t.access, t.data),
           fragment("CASE WHEN ? = 'readable' THEN ?->>'title' END", t.access, t.data),
           fragment("CASE WHEN ? = 'readable' THEN ? END", t.access, t.status),
           fragment("CASE WHEN ? = 'readable' THEN ? END", t.access, t.assignee),
           fragment("?->>'due_at'", t.data), fragment("?->>'due_kind'", t.data)}

    {visible, restricted} =
      ReadModels.repo().all(query, log: false) |> Enum.split_with(&(elem(&1, 0) == "readable"))

    {Enum.map(visible, &item/1), Enum.map(restricted, &item/1)}
  end

  defp order(p) do
    dir = if p.dir == :desc, do: :desc_nulls_last, else: :asc_nulls_last
    [{dir, key(p.sort)}]
  end

  defp key(:due),
    do: dynamic([t], fragment("CASE WHEN ? = 'readable' THEN ? END", t.access, t.deadline))

  defp key(:title),
    do:
      dynamic(
        [t],
        fragment(
          ~s|CASE WHEN ? = 'readable' THEN lower((?->>'title') COLLATE "und-x-icu") END|,
          t.access,
          t.data
        )
      )

  defp key(:assignee),
    do: dynamic([t], fragment("CASE WHEN ? = 'readable' THEN ? END", t.access, t.assignee))

  defp key(:status),
    do:
      dynamic(
        [t],
        fragment(
          "CASE WHEN ? = 'readable' THEN array_position(ARRAY['todo','in_progress','done'], ?) END",
          t.access,
          t.status
        )
      )

  defp item({"restricted", _, _, _, _, _, due, kind}),
    do: %Crm.Domain.Values.RestrictedTaskPageItem{
      due_at: timestamp(due),
      due_kind: atom(kind),
      owner_name: nil
    }

  defp item({"readable", group, id, title, status, assignee, due, kind}),
    do: %Crm.Domain.Values.TaskPageItem{
      task_id: id,
      title: title,
      status: atom(status),
      assignee_id: assignee,
      due_at: timestamp(due),
      due_kind: atom(kind),
      due_group: atom(group)
    }

  defp timestamp(nil), do: nil

  defp timestamp(value) do
    {:ok, at, 0} = DateTime.from_iso8601(value)
    at
  end

  defp atom(nil), do: nil
  defp atom(value), do: String.to_existing_atom(value)
end
