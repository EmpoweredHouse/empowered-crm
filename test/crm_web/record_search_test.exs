defmodule CrmWeb.RecordSearchTest do
  use CrmWeb.LiveCase

  alias CrmWeb.{RecordQueryImpl, RecordQueryMock, RecordSearch}
  alias EhosContract.Auth.{Session, Testing}

  setup %{conn: conn} do
    %{session: get_session(signed_in(conn))}
  end

  test "a signed-in member gets four independent groups with fixed destinations", %{
    session: session
  } do
    company = given("crm.add_company", %{name: "Renewal"}, :company_id)
    person = given("crm.add_person", %{name: %{first_name: "Renewal"}}, :person_id)
    task = given("crm.create_task", %{title: "Renewal"}, :task_id)
    deal = given("crm.create_opportunity", %{name: "Renewal"}, :opportunity_id)
    search = RecordSearch.load(session, RecordSearch.new("Renewal"))

    assert search.status == :ready

    for {kind, id, path} <- [
          {:company, company, "/companies/#{company}"},
          {:person, person, "/people/#{person}"},
          {:task, task, "/tasks/#{task}"},
          {:opportunity, deal, "/opportunities/#{deal}"}
        ] do
      assert search.groups[kind] == {:ok, [%{kind: kind, id: id, label: "Renewal"}]}
      assert {_, {:ok, ^path}} = RecordSearch.open(session, search, {kind, id})
    end

    assert {_, :stale} = RecordSearch.open(session, search, {:task, deal})
    assert {_, :stale} = RecordSearch.open(session, search, {"crm.delete_task", task})
    refute inspect(search) =~ "Renewal"
  end

  test "the same label and ID in different groups resolve by kind", %{session: session} do
    Hammox.stub(RecordQueryMock, :read, fn
      _, "crm.search_tasks", _ ->
        {:ok, [%{kind: :task, id: "shared", label: "Renewal"}]}

      _, "crm.search_opportunities", _ ->
        {:ok, [%{kind: :opportunity, id: "shared", label: "Renewal"}]}

      _, _, _ ->
        {:ok, []}
    end)

    search = RecordSearch.load(session, RecordSearch.new("Renewal"))
    assert {_, {:ok, "/tasks/shared"}} = RecordSearch.open(session, search, {:task, "shared"})

    assert {_, {:ok, "/opportunities/shared"}} =
             RecordSearch.open(session, search, {:opportunity, "shared"})
  end

  test "an unavailable group retries alone and keeps the selected page", %{session: session} do
    Hammox.stub(RecordQueryMock, :read, fn
      _, "crm.search_tasks", _ ->
        {:error, :not_caught_up}

      _, "crm.search_opportunities", _ ->
        {:ok, [%{kind: :opportunity, id: "d", label: "Renewal"}]}

      _, _, _ ->
        {:ok, []}
    end)

    search = RecordSearch.load(session, RecordSearch.new("Renewal", 2))
    assert search.groups.task == :unavailable
    assert search.groups.person == :empty
    assert {:ok, [_]} = search.groups.opportunity

    Hammox.expect(RecordQueryMock, :read, fn _, "crm.search_tasks", %{term: "Renewal", page: 2} ->
      {:ok, []}
    end)
    |> Hammox.stub(:read, fn _, name, _ ->
      send(self(), {:unexpected, name})
      {:error, :failed}
    end)

    retried = RecordSearch.retry(session, search, :task)
    assert retried.groups == %{search.groups | task: :empty}
    refute_received {:unexpected, _}
  end

  test "revoking a sibling grant during retry removes its hits and restoration reloads them", %{
    session: session,
    conn: conn
  } do
    id = given("crm.create_task", %{title: "Renewal"}, :task_id)
    given("crm.create_opportunity", %{name: "Renewal"})
    pending = RecordSearch.new("Renewal")
    result = RecordSearch.load(session, pending)

    for grant <- ~w(crm.search_tasks crm.list_tasks crm.find_task) do
      limited = get_session(signed_in(conn, "member-tim", without([grant])))
      reduced = RecordSearch.retry(limited, result, :opportunity)
      assert reduced.groups == %{result.groups | task: :denied}
      assert RecordSearch.accept(limited, pending, result).groups == reduced.groups
      assert {updated, :denied} = RecordSearch.open(limited, result, {:task, id})
      assert updated.groups == reduced.groups
      assert RecordSearch.retry(session, reduced, :task).groups == result.groups
    end
  end

  test "delayed replies cannot replace a newer search or reopen a deleted task", %{
    session: session
  } do
    id = given("crm.create_task", %{title: "Renewal"}, :task_id)
    pending = RecordSearch.new("Renewal")
    reply = RecordSearch.load(session, pending)
    newer = RecordSearch.new("Renewal")
    assert RecordSearch.accept(session, newer, reply) == newer
    current = RecordSearch.accept(session, pending, reply)
    assert current.groups == reply.groups
    given("crm.delete_task", %{task_id: id})
    assert {updated, :stale} = RecordSearch.open(session, current, {:task, id})
    assert updated.groups.task == :empty
    assert RecordSearch.accept(session, updated, reply) == updated
  end

  test "a new scope removes only its kind and changing members discards the search", %{
    session: session,
    conn: conn
  } do
    given("crm.create_task", %{title: "Renewal"})
    id = given("crm.create_opportunity", %{name: "Renewal"}, :opportunity_id)
    pending = RecordSearch.new("Renewal")
    reply = RecordSearch.load(session, pending)
    scopes = %{"crm.find_opportunity" => %{"opportunity_id" => [id]}}
    token = Testing.sign_in("member-tim", member_capabilities(), scopes: scopes)
    restricted = %{Session.session_key() => token}
    updated = RecordSearch.accept(restricted, pending, reply)
    assert updated.groups == %{reply.groups | opportunity: :denied}
    other = get_session(signed_in(conn, "another-member"))
    assert {cleared, :expired} = RecordSearch.open(other, reply, {:opportunity, id})
    assert cleared.groups == %{}
    assert cleared.params == nil
    assert RecordSearch.retry(other, cleared, :task) == cleared
  end

  test "the board route and dot segments are never accepted as record destinations", %{
    session: session
  } do
    Hammox.stub(RecordQueryMock, :read, fn
      _, "crm.search_opportunities", _ ->
        {:ok,
         for(id <- ["board", ".", ".."], do: %{kind: :opportunity, id: id, label: "Renewal"})}

      _, _, _ ->
        {:ok, []}
    end)

    search = RecordSearch.load(session, RecordSearch.new("Renewal"))

    for id <- ["board", ".", ".."] do
      assert {_, :stale} = RecordSearch.open(session, search, {:opportunity, id})
    end
  end

  test "sign-out and failed renewal clear the entire result set", %{session: session} do
    given("crm.create_task", %{title: "Renewal"})
    pending = RecordSearch.new("Renewal")
    search = RecordSearch.load(session, pending)
    assert {:ok, [_]} = search.groups.task

    EhosContract.Clock.at(DateTime.add(EhosContract.Clock.now(), 1, :hour), fn ->
      failed = RecordSearch.retry(session, search, :task)
      assert failed.status == :unavailable
      assert failed.groups == %{}
    end)

    :ok = Testing.sign_out(Map.fetch!(session, Session.session_key()))

    for result <- [
          RecordSearch.accept(session, pending, search),
          RecordSearch.retry(session, search, :task)
        ] do
      assert result.status == :expired
      assert result.groups == %{}
      assert RecordSearch.accept(session, result, search) == result
    end
  end

  test "a failed read leaves no exception details in the result and preserves other groups", %{
    session: session
  } do
    Hammox.stub(RecordQueryMock, :read, fn
      _, "crm.search_tasks", _ -> raise DBConnection.ConnectionError, "private marker"
      actor, name, params -> RecordQueryImpl.read(actor, name, params)
    end)

    result = RecordSearch.load(session, RecordSearch.new("Renewal"))

    assert result.groups == %{
             task: :unavailable,
             opportunity: :empty,
             company: :empty,
             person: :empty
           }
  end
end
