defmodule CrmWeb.DirectorySearchApiTest do
  use CrmWeb.ApiCase

  import ExUnit.CaptureLog

  alias EhosContract.Auth.Testing

  @companies ~w(crm.search_companies crm.list_companies crm.find_company)
  @people ~w(crm.search_people crm.list_people crm.find_person)

  setup do
    %{token: member("directory-editor")}
  end

  test "a page contains only the kind, identity and display name of each match", %{token: token} do
    company =
      create(token, "crm.add_company", %{name: "North", account_owner_id: "owner"}, "company_id")

    person =
      create(
        token,
        "crm.add_person",
        %{
          name: %{first_name: "Ana", last_name: "North"},
          emails: %{primary_email: "hidden@example.org"},
          company_id: company
        },
        "person_id"
      )

    assert page(token, "crm.search_companies", " nOrTh ") == [hit("company", company, "North")]
    assert page(token, "crm.search_people", "north") == [hit("person", person, "Ana North")]
    assert page(token, "crm.search_people", "hidden") == []
  end

  test "case folding includes accented display names", %{token: token} do
    for [search | _] <- [@companies, @people] do
      match = add(token, search, "Łódź")
      assert page(token, search, "ŁÓDŹ") == [match]
    end
  end

  test "each kind requires its own three grants and a credential on every page", %{token: token} do
    for [search, list, find] = grants <- [@companies, @people] do
      %{"id" => id, "kind" => kind} = add(token, search, "Atlas")
      assert get(build_conn(), "/api/queries/#{search}?term=Atlas").status == 401
      assert [_] = page(Testing.credential("reader", grants), search, "Atlas")

      for withheld <- grants do
        reduced = Testing.credential("reader", grants -- [withheld])

        for number <- [1, 2] do
          assert json_response(query(reduced, search, %{term: "Atlas", page: number}), 403) ==
                   %{"refused" => "missing_capability"}
        end
      end

      direct = Testing.credential("reader", [find])
      assert %{"name" => _} = row(query(direct, find, %{"#{kind}_id" => id}))

      assert json_response(query(direct, search, %{term: "Atlas"}), 403) == %{
               "refused" => "missing_capability"
             }

      assert query(Testing.credential("reader", [list]), list, %{}).status == 200
    end
  end

  test "an expired credential cannot read the next page", %{token: token} do
    EhosContract.Clock.at(DateTime.add(EhosContract.Clock.now(), 1, :hour), fn ->
      assert query(token, "crm.search_people", %{term: "Atlas", page: 2}).status == 401
    end)
  end

  test "even a scope on only one grant prevents an unrestricted directory search" do
    ref = observe_queries()

    for [search | _] = grants <- [@companies, @people],
        capability <- grants,
        scopes <- [
          %{},
          %{"company_id" => []},
          %{"company_id" => ["one"]},
          %{"person_id" => ["only-this-record"]}
        ] do
      limited = Testing.credential("restricted", grants, %{capability => scopes})
      assert %{"refused" => reason} = json_response(query(limited, search, %{term: "Atlas"}), 403)
      assert reason in ["unscoped_grant", "outside_scope"]
    end

    refute_received {^ref, _, _}
    assert ["crm.find_company", "refused"] in decisions("restricted")
  end

  test "EHOS records the three decisions and the refused grant on a later request" do
    reader =
      Testing.credential("audited", @companies, %{
        "crm.find_person" => %{"person_id" => ["other"]}
      })

    assert page(reader, "crm.search_companies", "Atlas") == []
    assert decisions("audited") == Enum.sort(for name <- @companies, do: [name, "allowed"])

    revoked = Testing.credential("revoked", @people -- ["crm.find_person"])
    assert query(revoked, "crm.search_people", %{term: "Atlas"}).status == 403
    assert ["crm.find_person", "refused"] in decisions("revoked")
  end

  test "exact, prefix and substring matches rank by normalized name then stable ID", %{
    token: token
  } do
    for [search | _] <- [@companies, @people] do
      middle = add(token, search, "In Atlas")
      last = add(token, search, "Atlas Zoo")
      first = add(token, search, "atlas Bay")
      exact = add(token, search, "Atlas")
      assert page(token, search, "aTLaS") == [exact, first, last, middle]

      tied = for _ <- 1..43, do: add(token, search, "Twin")
      expected = Enum.sort_by(tied, & &1["id"]) |> Enum.chunk_every(20)

      for _ <- 1..2 do
        assert for(n <- 1..3, do: page(token, search, "twin", n)) == expected
      end

      assert page(token, search, "Twin", 4) == []
    end
  end

  test "the database returns only the requested page before decoding", %{token: token} do
    for _ <- 1..21, do: add(token, "crm.search_people", "Bounded")
    ref = observe_queries()
    assert length(page(token, "crm.search_people", "Bounded")) == 20
    assert_received {^ref, sql, 20}
    assert sql =~ "ORDER BY"
    assert sql =~ "LIMIT"
    refute sql =~ "Bounded"
    refute_received {^ref, _, _}
  end

  test "wildcard characters match literally", %{token: token} do
    for [search | _] <- [@companies, @people] do
      add(token, search, "Plain")

      for symbol <- ["%", "_", "\\"] do
        only = add(token, search, "A#{symbol}B")
        assert page(token, search, symbol) == [only]
      end
    end
  end

  test "malformed parameters are refused and invalid bounds do no directory SQL", %{token: token} do
    ref = observe_queries()

    for [search | _] <- [@companies, @people] do
      for params <- [%{}, %{term: ["a"]}, %{term: "a", page: "x"}, %{term: "a", page: "1.5"}] do
        assert %{"invalid" => _} = json_response(query(token, search, params), 422)
      end

      for term <- ["", "  ", String.duplicate("é", 65), String.duplicate(" ", 128) <> "x"] do
        assert page(token, search, term) == []
      end

      for number <- [-1, 0, 101, 9_223_372_036_854_775_807] do
        assert page(token, search, "Atlas", number) == []
      end
    end

    refute_received {^ref, _, _}
    assert page(token, "crm.search_companies", String.duplicate("é", 64), 100) == []
    assert_received {^ref, sql, 0}
    assert sql =~ "LIMIT"
    assert sql =~ "OFFSET"
  end

  test "trash hides a match, restore brings it back and destruction removes it", %{token: token} do
    for [search | _] <- [@companies, @people] do
      %{"id" => id, "kind" => kind} = record = add(token, search, "Atlas")
      target = %{"#{kind}_id" => id}
      accepted(command(token, "crm.delete_#{kind}", target))
      assert page(token, search, "Atlas") == []
      accepted(command(token, "crm.restore_#{kind}", target))
      assert page(token, search, "Atlas") == [record]
      accepted(command(token, "crm.delete_#{kind}", target))
      accepted(command(token, "crm.destroy_#{kind}", target))
      assert page(token, search, "Atlas") == []
    end
  end

  test "erasing a person removes the name and a missing name never falls back to email", %{
    token: token
  } do
    create(
      token,
      "crm.add_person",
      %{name: %{first_name: "  "}, emails: %{primary_email: "atlas@example.org"}},
      "person_id"
    )

    create(
      token,
      "crm.add_person",
      %{emails: %{primary_email: "atlas2@example.org"}},
      "person_id"
    )

    record = add(token, "crm.search_people", "Atlas")
    assert page(token, "crm.search_people", "Atlas") == [record]

    assert {:ok, :erased} =
             EhosContract.erase(:person, record["id"],
               actor: EhosContract.Actor.system(:mail_sync)
             )

    assert page(token, "crm.search_people", "Atlas") == []
  end

  test "search terms stay out of request URLs in the endpoint and debug logs", %{token: token} do
    term = "private-search-marker"
    assert Phoenix.Logger.filter_values(%{"term" => term}) == %{"term" => "[FILTERED]"}
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    log =
      capture_log([level: :debug], fn ->
        for [search | _] <- [@companies, @people] do
          conn = query(token, search, %{term: term})
          assert conn.status == 200
          refute conn.query_string =~ term
        end
      end)

    assert log =~ "GET /api/queries/crm.search_companies"
    assert log =~ "ehos_contract_auth_decisions"
    refute log =~ term
  end

  defp add(token, "crm.search_companies", label) do
    id = create(token, "crm.add_company", %{name: label}, "company_id")
    hit("company", id, label)
  end

  defp add(token, "crm.search_people", label) do
    id = create(token, "crm.add_person", %{name: %{first_name: label}}, "person_id")
    hit("person", id, label)
  end

  defp hit(kind, id, label), do: %{"kind" => kind, "id" => id, "label" => label}

  defp page(token, search, term, number \\ nil) do
    params = if number, do: %{term: term, page: number}, else: %{term: term}
    response = json_response(query(token, search, params), 200)
    assert Map.keys(response) == ["rows"]
    response["rows"]
  end

  defp decisions(subject) do
    Crm.Repo.query!(
      "SELECT capability, outcome FROM ehos_contract_auth_decisions WHERE subject = $1 ORDER BY capability",
      [subject]
    ).rows
  end

  defp observe_queries do
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.observe/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    ref
  end

  def observe(_, _, %{query: query, result: {:ok, %{num_rows: count}}}, {pid, ref})
      when pid == self() do
    if query =~ ~r/FROM "(companies|people)"/, do: send(pid, {ref, query, count})
  end

  def observe(_, _, _, _), do: :ok
end
