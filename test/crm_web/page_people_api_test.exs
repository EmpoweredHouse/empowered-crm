defmodule CrmWeb.PagePeopleApiTest do
  use CrmWeb.ApiCase

  alias EhosContract.Auth.Testing
  @people ~w(crm.page_people crm.list_people crm.find_person)
  @companies ~w(crm.list_companies crm.find_company)

  setup do
    %{token: member("anna")}
  end

  test "equal full names cross page boundaries once in either direction", %{token: token} do
    same = for _ <- 1..3, do: add(token, %{name: %{first_name: "Ben", last_name: "Lee"}})
    first = add(token, %{name: %{first_name: "Anna", last_name: "LEE"}})
    missing = add(token, %{job_title: "Analyst"})

    for {dir, expected} <- [
          {"asc", [first | Enum.sort(same)]},
          {"desc", Enum.sort(same) ++ [first]}
        ] do
      pages = for n <- 1..3, do: ids(token, %{page: n, page_size: 2, dir: dir})
      assert pages == Enum.chunk_every(expected ++ [missing], 2)
    end
  end

  test "the default page stops at 25 and the largest valid inputs still read one page", %{
    token: token
  } do
    term = String.duplicate("ó", 64)
    filter = Jason.encode!(leaf("job_title", "eq", term))
    padded = filter <> String.duplicate(" ", 4096 - byte_size(filter))
    people = Enum.sort(for _ <- 1..26, do: add(token, %{job_title: term}))
    assert ids(token, %{}) == Enum.take(people, 25)
    assert ids(token, %{page: 2}) == Enum.drop(people, 25)
    assert ids(token, %{page_size: 100, q: term, filter: padded}) == people
    ref = observe()
    assert ids(token, %{filter: padded <> " "}) == []
    refute_received {^ref, _, _}
    assert ids(token, %{page: 1000, page_size: 100}) == []
    assert_received {^ref, _, 0}
  end

  test "people page by current active company names with missing names last", %{token: token} do
    [zulu, mike, bravo, alpha, blank] =
      companies =
      Enum.sort(
        for n <- 1..5, do: create(token, "crm.add_company", %{name: "Initial #{n}"}, "company_id")
      )

    z = add(token, %{company_id: zulu})
    m = add(token, %{company_id: mike})
    b = add(token, %{company_id: bravo})
    tied = Enum.sort(for _ <- 1..3, do: add(token, %{company_id: alpha}))
    unnamed = add(token, %{company_id: blank})
    missing = add(token, %{})

    for {id, name} <- Enum.zip(companies, ["Zulu", "Mike", "Bravo", "alpha", "   "]) do
      accepted(command(token, "crm.edit_company", %{company_id: id, name: name}))
    end

    accepted(command(token, "crm.delete_company", %{company_id: bravo}))
    last = Enum.sort([b, unnamed, missing])

    for {dir, expected} <- [{"asc", tied ++ [m, z]}, {"desc", [z, m | tied]}] do
      pages = for n <- 1..3, do: ids(token, %{sort: "company", dir: dir, page: n, page_size: 3})
      assert pages == Enum.chunk_every(expected ++ last, 3)
    end

    filter = Jason.encode!(leaf("company_id", "eq", bravo))
    assert ids(token, %{sort: "company", filter: filter}) == [b]
    accepted(command(token, "crm.restore_company", %{company_id: bravo}))
    assert ids(token, %{sort: "company"}) == tied ++ [b, m, z] ++ Enum.sort([unnamed, missing])
    accepted(command(token, "crm.delete_company", %{company_id: bravo}))
    accepted(command(token, "crm.destroy_company", %{company_id: bravo}))
    assert ids(token, %{filter: unknown("company_id")}) == Enum.sort([b, missing])
  end

  test "every people grant is rechecked before record SQL and a new credential recovers", %{
    token: token
  } do
    id = add(token, %{job_title: "Lead"})
    reader = Testing.credential("ben", @people)
    assert ids(reader, %{}) == [id]
    ref = observe()
    assert get(build_conn(), "/api/queries/crm.page_people").status == 401

    for grant <- @people, restricted <- restricted(@people, grant) do
      assert query(restricted, "crm.page_people", %{}).status == 403
    end

    refute_received {^ref, _, _}
    assert ids(Testing.credential("ben", @people), %{}) == [id]
    legacy = Testing.credential("ben", ["crm.list_people", "crm.find_person"])
    assert [%{"person_id" => ^id}] = rows(query(legacy, "crm.list_people", %{}))
    assert row(query(legacy, "crm.find_person", %{person_id: id}))["person_id"] == id
  end

  test "company access is conditional and losing it cannot broaden an OR", %{token: token} do
    company = create(token, "crm.add_company", %{name: "North"}, "company_id")
    id = add(token, %{company_id: company, job_title: "Lead"})

    filter =
      Jason.encode!(%{
        "or" => [leaf("job_title", "eq", "Lead"), leaf("company_id", "eq", company)]
      })

    args = [%{sort: "company"}, %{filter: filter}, %{filter: unknown("company_id")}]
    grants = @people ++ @companies
    reader = Testing.credential("ben", grants)
    assert ids(reader, %{filter: filter}) == [id]
    original = rows(query(reader, "crm.page_people", %{}))
    ref = observe()
    assert rows(query(reader, "crm.page_people", %{sort: "company"})) == original
    assert_received {^ref, company_sql, 1}
    assert company_sql =~ ~r/LEFT OUTER JOIN "companies".*ORDER BY .*lower.*LIMIT/

    for grant <- @companies, restricted <- restricted(grants, grant), params <- args do
      assert ids(restricted, params) == []
    end

    refute_received {^ref, _, _}
    assert ids(Testing.credential("ben", @people), %{sort: "job"}) == [id]
    assert_received {^ref, sql, 1}
    refute sql =~ "companies"
    assert ids(Testing.credential("ben", grants), %{sort: "company"}) == [id]
    assert ids(Testing.credential("ben", grants), %{filter: filter}) == [id]
    assert ids(token, %{filter: unknown("company_id")}) == []
    accepted(command(token, "crm.move_person_to_company", %{person_id: id}))
    assert ids(token, %{filter: unknown("company_id")}) == [id]
    assert ids(token, %{filter: Jason.encode!(leaf("company_id", "eq", company))}) == []
  end

  test "duplicate keys invalidate the entire filter before record SQL", %{token: token} do
    id = add(token, %{job_title: "Lead"})
    reader = Testing.credential("ben", @people)
    matching = Jason.encode!(leaf("job_title", "eq", "Lead"))
    unavailable = Jason.encode!(leaf("company_id", "eq", "other"))
    valid = ~s({"and":[#{matching}]})
    assert ids(reader, %{filter: valid}) == [id]
    ref = observe()

    for filter <- [
          ~s({"and":[#{matching}],"and":[#{unavailable}]}),
          ~s({"and":[#{unavailable}],"and":[#{matching}]}),
          ~S({"field":"job_title","field":"company_id","op":"eq","value":"Lead"}),
          ~S({"field":"company_id","field":"job_title","op":"eq","value":"Lead"}),
          ~S({"field":"job_title","field":"job_title","op":"eq","value":"Lead"}),
          ~S({"field":"job_title","fi\u0065ld":"job_title","op":"eq","value":"Lead"}),
          ~S({"or":[{"and":[{"field":"job_title","op":"eq","value":"Lead","value":"Other"}]}]})
        ] do
      assert ids(reader, %{filter: filter}) == []
    end

    refute_received {^ref, _, _}
    assert ids(reader, %{filter: valid}) == [id]
  end

  test "typed errors and invalid semantics never read records", %{token: token} do
    add(token, %{job_title: "Lead"})
    ref = observe()

    for args <- [
          %{q: <<0>>},
          %{page: "one"},
          %{dir: "reverse"},
          %{sort: "owner"},
          %{in_trash: "sometimes"}
        ] do
      assert query(token, "crm.page_people", args).status == 422
    end

    for args <- [
          %{page: 0},
          %{page: 1001},
          %{page_size: -1},
          %{page_size: 101},
          %{q: String.duplicate("ó", 65)},
          %{q: "  "},
          %{filter: "{"},
          %{filter: String.duplicate(" ", 4097)},
          %{filter: ~s({"field":"secret","field":"job_title","op":"unknown"})}
        ] do
      assert ids(token, args) == []
    end

    for bad <- [
          leaf("secret", "eq", "x"),
          leaf("company_id", "contains", "x"),
          leaf("job_title", "eq", <<0>>),
          leaf("job_title", "eq", false)
        ] do
      tree = %{"or" => [leaf("job_title", "eq", "Lead"), bad]}
      assert ids(token, %{filter: Jason.encode!(tree)}) == []
    end

    refute_received {^ref, _, _}
  end

  test "SQL pages only matching rows and agrees with literal fixture filters", %{token: token} do
    jobs = ["Ó%_\\one", "Ó%_\\two", "Óther", nil]

    fixtures =
      for job <- jobs do
        %{"person_id" => add(token, %{job_title: job}), "job_title" => job}
      end

    tree = %{
      "and" => [
        leaf("job_title", "contains", "ó%_\\"),
        %{"or" => [leaf("job_title", "eq", hd(jobs)), leaf("job_title", "eq", Enum.at(jobs, 1))]}
      ]
    }

    {:ok, match} = Crm.DirectoryFilters.compile(:person, tree, %{person: %{"job_title" => :text}})
    expected = fixtures |> Enum.filter(match) |> Enum.map(& &1["person_id"])
    params = %{filter: Jason.encode!(tree), sort: "job", q: "ó%_\\"}
    assert ids(token, params) == expected
    assert ids(token, %{q: "ó%_\\", sort: "job"}) == expected
    assert ids(token, %{filter: unknown("job_title")}) == [List.last(fixtures)["person_id"]]
    ref = observe()
    assert ids(token, Map.merge(params, %{page_size: 1, page: 2})) == tl(expected)
    assert_received {^ref, sql, 1}
    assert sql =~ ~r/WHERE .*strpos.*ORDER BY .*LIMIT .*OFFSET /
    refute sql =~ "ó%"
    refute_received {^ref, _, _}
  end

  test "name, job, email and added order use current data and nulls last", %{token: token} do
    a =
      add(token, %{
        name: %{first_name: "Ana", last_name: "West"},
        emails: %{primary_email: "a@example.org"},
        job_title: "alpha"
      })

    b =
      add(token, %{
        name: %{first_name: "Ben", last_name: "East"},
        emails: %{primary_email: "b@example.org"},
        job_title: "Beta"
      })

    c = add(token, %{})

    for sort <- ~w(name email job added) do
      assert ids(token, %{sort: sort}) == [a, b, c]

      assert ids(token, %{sort: sort, dir: "desc"}) ==
               if(sort == "added", do: [c, b, a], else: [b, a, c])
    end

    assert ids(token, %{q: "ANA west"}) == [a]
    assert ids(token, %{q: "A@EXAMPLE"}) == [a]
    assert ids(token, %{q: "alpha"}) == [a]
    accepted(command(token, "crm.delete_person", %{person_id: a}))
    assert ids(token, %{}) == [b, c]
    assert ids(token, %{in_trash: true}) == [a]
    accepted(command(token, "crm.restore_person", %{person_id: a}))
    assert ids(token, %{}) == [b, a, c]

    assert {:ok, :erased} =
             EhosContract.erase(:person, a, actor: EhosContract.Actor.system(:mail_sync))

    for q <- ["ANA west", "A@EXAMPLE", "alpha"], do: assert(ids(token, %{q: q}) == [])
    accepted(command(token, "crm.delete_person", %{person_id: b}))
    accepted(command(token, "crm.destroy_person", %{person_id: b}))
    assert ids(token, %{in_trash: true}) == []
    assert ids(token, %{q: "Ben"}) == []
  end

  test "search and filter operands stay out of request and SQL logs", %{token: token} do
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    args = %{
      q: "private-search-marker",
      filter: Jason.encode!(leaf("job_title", "eq", "private-job-marker"))
    }

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        conn = query(token, "crm.page_people", args)
        assert conn.status == 200 and conn.query_string == ""
        denied = get(build_conn(), "/api/queries/crm.page_people", args)
        assert denied.status == 401 and denied.query_string == ""
      end)

    assert log =~ "GET /api/queries/crm.page_people"
    assert log =~ "ehos_contract_auth_decisions"
    refute log =~ "private-search-marker"
    refute log =~ "private-job-marker"
  end

  defp restricted(grants, grant),
    do: [
      Testing.credential("ben", grants -- [grant]),
      Testing.credential("ben", grants, %{grant => %{"person_id" => ["one"]}}),
      Testing.credential("ben", grants, %{grant => %{}})
    ]

  defp observe do
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.observe/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    ref
  end

  @spec observe(list(), map(), map(), {pid(), reference()}) :: :ok
  def observe(_, _, %{query: query, result: {:ok, %{num_rows: count}}}, {pid, ref})
      when pid == self() do
    if query =~ ~r/FROM "(companies|people)"/, do: send(pid, {ref, query, count})
    :ok
  end

  def observe(_, _, _, _), do: :ok

  defp leaf(field, op, value), do: %{"field" => field, "op" => op, "value" => value}
  defp unknown(field), do: Jason.encode!(%{"field" => field, "op" => "unknown"})
  defp add(token, params), do: create(token, "crm.add_person", params, "person_id")

  defp ids(token, params),
    do: Enum.map(rows(query(token, "crm.page_people", params)), & &1["person_id"])
end
