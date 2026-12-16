defmodule CrmWeb.QualificationsTest do
  use CrmWeb.ApiCase
  @read ~w(crm.list_companies crm.find_company crm.list_company_qualifications)
  @count "crm.set_company_employee_count"
  test "negative employee count refuses without append and zero appends exactly once" do
    t = member("anna")
    p = Map.put(company(t), :employee_count, -1)
    n = count()

    assert %{"rejected" => "valid_company_employee_count"} =
             json_response(command(t, @count, p, Ecto.UUID.generate()), 422)

    assert count() == n
    key = Ecto.UUID.generate()
    accepted(command(t, @count, %{p | employee_count: 0}, key))
    assert count() == n + 1
    accepted(command(t, @count, %{p | employee_count: 0}, key))
    assert command(t, @count, p, key).status == 409
    revoked = credential("anna", [@count | @read])
    assert command(revoked, @count, %{p | employee_count: 0}, key).status == 403
    assert count() == n + 1
  end

  test "all named refusals leave the log unchanged and all six operations accept exact retries" do
    t = member("anna")

    for name <- Crm.Companies.Qualifications.commands() do
      f = Crm.DeclarationFixtures.requests(to_string(name), t)
      action = "crm.#{name}"

      for {rule, input} <- f.refusals do
        n = count()

        assert %{"rejected" => ^rule} =
                 json_response(command(t, action, input, Ecto.UUID.generate()), 422)

        assert count() == n
      end

      key = Ecto.UUID.generate()
      n = count()
      accepted(command(t, action, f.success, key))
      accepted(command(t, action, f.success, key))
      assert command(t, action, %{f.success | expected_revision: 99}, key).status == 409
      assert count() == n + 1
    end
  end

  test "industry retries compare the original directory version even after archival" do
    t = member("anna")
    p = Crm.DeclarationFixtures.requests("set_company_industry", t).success
    key = Ecto.UUID.generate()
    action = "crm.set_company_industry"
    accepted(command(t, action, p, key))

    accepted(
      command(t, "crm.archive_industry", %{
        industry_id: p.industry_id,
        tree_id: "directory",
        expected_version: p.expected_tree_version
      })
    )

    n = count()
    accepted(command(t, action, p, key))

    assert command(t, action, %{p | expected_tree_version: p.expected_tree_version + 1}, key).status ==
             409

    limited = credential("anna", [action, "crm.edit_company" | @read])
    assert command(limited, action, p, key).status == 403
    assert count() == n
  end

  test "a thousand retained nodes expand after validation without consuming filter or depth budgets" do
    nodes =
      for n <- 1..1000,
          do: %{industry_id: to_string(n), parent_id: if(n > 1, do: "1"), archived: n > 1}

    cat = %{company: %{"industry_id" => {:choice, ["1"]}}, industry_nodes: nodes}
    f = eq("industry_id", "1")

    assert {:ok, {:leaf, "industry_id", :identifier, "in", ids}} =
             Crm.DirectoryFilters.validate(:company, f, cat)

    assert length(Enum.uniq(ids)) == 1000
    {:ok, matches} = Crm.DirectoryFilters.compile(:company, f, cat)
    assert matches.(%{"industry_id" => "1000"})
    refute matches.(%{"industry_id" => nil})

    assert {:error, :invalid_filter} =
             Crm.DirectoryFilters.compile(:company, %{"or" => List.duplicate(f, 64)}, cat)
  end

  test "ordered active and trash batches preserve zero, false and unknown, redact industry revisions and enforce limits" do
    t = member("anna")
    f = Crm.DeclarationFixtures.requests("list_company_qualifications", t)
    [unknown, trash, known] = String.split(f.success.record_ids, ",")

    assert [
             %{"company_id" => ^unknown, "icp" => nil, "employee_count" => nil},
             %{
               "company_id" => ^known,
               "icp" => false,
               "employee_count" => 0,
               "icp_revision" => 1,
               "employee_count_revision" => 1
             }
           ] = batch(t, f.success)

    assert [%{"company_id" => ^trash, "lifecycle_revision" => 1}] =
             batch(t, Map.put(f.success, :in_trash, true))

    ids = [known | Enum.map(1..99, fn _ -> Ecto.UUID.generate() end)]
    assert [%{"company_id" => ^known}] = batch(t, %{record_ids: Enum.join(ids, ",")})

    for invalid <- [
          known <> "," <> known,
          known <> ",",
          known <> ",bad",
          Enum.join([unknown | ids], ",")
        ],
        do: assert(batch(t, %{record_ids: invalid}) == [])

    p = Crm.DeclarationFixtures.requests("set_company_industry", t).success
    accepted(command(t, "crm.set_company_industry", p))
    [visible] = batch(t, %{record_ids: p.company_id})
    assert visible["industry_id"] == p.industry_id and visible["industry_revision"] == 1
    [hidden] = batch(credential("ben", @read), %{record_ids: p.company_id})
    assert is_nil(hidden["industry_id"]) and is_nil(hidden["industry_revision"])

    for action <- ["delete", "restore", "delete", "destroy"],
        do: accepted(command(t, "crm.#{action}_company", %{company_id: p.company_id}))

    assert [] == batch(t, %{record_ids: p.company_id, in_trash: true})
    assert [] == batch(t, %{record_ids: p.company_id})
  end

  test "an active parent includes archived descendants once, before pagination, with SQL and memory parity" do
    t = member("anna")
    parent = node(t, 0, "Manufacturing", nil)
    child = node(t, 1, "Pharmaceutical", parent)
    other = node(t, 2, "Other", nil)
    for i <- 1..26, do: create(t, "crm.add_company", %{name: "A#{i}"}, "company_id")
    a = company(t)
    b = company(t)

    for {p, id} <- [{a, child}, {b, parent}] do
      accepted(
        command(
          t,
          "crm.set_company_industry",
          Map.merge(p, %{industry_id: id, expected_tree_version: 3})
        )
      )
    end

    accepted(
      command(t, "crm.archive_industry", %{
        tree_id: "directory",
        expected_version: 3,
        industry_id: child
      })
    )

    filter = eq("industry_id", parent)
    actor = EhosContract.Actor.credential("anna", CrmWeb.LiveCase.member_capabilities())
    cat = Crm.Companies.CompanyDirectoryRows.catalogue(actor)
    {:ok, pred} = Crm.DirectoryFilters.compile(:company, filter, cat)
    assert pred.(%{"industry_id" => child})
    refute pred.(%{"industry_id" => other})

    ids =
      for i <- 1..2 do
        [row] = page(t, filter, %{page_size: 1, page: i, dir: "desc"})
        row["company_id"]
      end

    assert ids == Enum.sort([a.company_id, b.company_id])
    assert page(t, filter, %{page_size: 1, page: 3}) == []
    assert page(t, %{"or" => [filter, eq("industry_id", child)]}, %{}) == []
    limited = credential("ben", ["crm.page_companies" | @read])
    assert page(limited, %{"or" => [filter, eq("name", "Example")]}, %{}) == []
    assert length(page(limited, eq("name", "Example"), %{})) == 2

    accepted(
      command(t, "crm.restore_industry", %{
        tree_id: "directory",
        expected_version: 4,
        industry_id: child
      })
    )

    accepted(
      command(t, "crm.move_industry", %{
        tree_id: "directory",
        expected_version: 5,
        industry_id: child,
        parent_id: other
      })
    )

    assert Enum.map(page(t, filter, %{}), & &1["company_id"]) == [b.company_id]
    assert Enum.map(page(t, eq("industry_id", other), %{}), & &1["company_id"]) == [a.company_id]
  end

  test "count and ICP stay independent, including across stale retries and lifecycle changes" do
    t = member("anna")
    p = company(t)
    empty = company(t)
    key = Ecto.UUID.generate()
    attrs = Map.put(p, :employee_count, 0)
    accepted(command(t, @count, attrs, key))
    accepted(command(t, "crm.set_company_icp", Map.put(p, :icp, false)))

    for f <- [
          eq("icp", false),
          eq("employee_count", 0),
          %{eq("employee_count", 1) | "op" => "lt"}
        ] do
      assert Enum.map(page(t, f, %{}), & &1["company_id"]) == [p.company_id]

      assert Enum.map(
               page(t, Map.drop(%{f | "op" => "unknown"}, ["value"]), %{}),
               & &1["company_id"]
             ) == [empty.company_id]
    end

    for invalid <- [nil, 1.2, "1", 9_223_372_036_854_775_808] do
      assert command(t, @count, Map.put(empty, :employee_count, invalid)).status == 422
    end

    accepted(command(t, "crm.delete_company", %{company_id: p.company_id}))

    assert [%{"icp" => false, "employee_count" => 0, "lifecycle_revision" => 1}] =
             batch(t, %{record_ids: p.company_id, in_trash: true})

    assert command(t, @count, %{attrs | expected_revision: 1, expected_lifecycle_revision: 1}).status ==
             422

    accepted(command(t, "crm.restore_company", %{company_id: p.company_id}))

    accepted(
      command(t, @count, %{
        attrs
        | expected_revision: 1,
          expected_lifecycle_revision: 2,
          employee_count: 7
      })
    )

    n = count()
    accepted(command(t, @count, attrs, key))
    assert command(t, @count, %{attrs | expected_lifecycle_revision: 2}, key).status == 409
    grants = [@count, "crm.edit_company" | @read]

    for denied <- [
          credential("anna", grants, %{}, act: %{"sub" => "other"}),
          credential("anna", grants, %{"crm.find_company" => %{"company_id" => [p.company_id]}})
        ] do
      assert command(denied, @count, attrs, key).status == 403

      assert query(denied, "crm.list_company_qualifications", %{record_ids: p.company_id}).status ==
               403
    end

    assert count() == n

    assert [
             %{
               "employee_count" => 7,
               "icp_revision" => 1,
               "employee_count_revision" => 2,
               "lifecycle_revision" => 2
             }
           ] = batch(t, %{record_ids: p.company_id})
  end

  test "workspace definitions require every source and contain no operands" do
    alias Crm.WorkspaceViews.Definition
    actor = EhosContract.Actor.credential("anna", CrmWeb.LiveCase.member_capabilities())
    ben = EhosContract.Actor.credential("ben", CrmWeb.LiveCase.without(["crm.get_industry_tree"]))

    for {field, v} <- [
          {"industry_id", Ecto.UUID.generate()},
          {"icp", true},
          {"employee_count", 0}
        ] do
      d = %{
        "version" => 1,
        "columns" => ["name", field],
        "sort" => "name",
        "dir" => "asc",
        "filter" => %{"field" => field, "op" => "unknown"}
      }

      assert Definition.available?(actor, :company, Jason.encode!(d))
      assert Definition.available?(ben, :company, Jason.encode!(d)) == (field != "industry_id")
      refute Definition.safe?(Jason.encode!(%{d | "filter" => eq(field, v)}))
    end
  end

  defp node(t, v, name, parent) do
    accepted(
      command(t, "crm.add_industry", %{
        name: name,
        tree_id: "directory",
        expected_version: v,
        parent_id: parent
      })
    )

    hd(row(query(t, "crm.get_industry_tree", %{}))["industries"])["industry_id"]
  end

  defp eq(field, value), do: %{"field" => field, "op" => "eq", "value" => value}

  defp page(t, f, opts),
    do: rows(query(t, "crm.page_companies", Map.put(opts, :filter, Jason.encode!(f))))

  defp batch(t, p), do: rows(query(t, "crm.list_company_qualifications", p))

  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)

  defp company(t),
    do: %{
      company_id: create(t, "crm.add_company", %{name: "Example"}, "company_id"),
      expected_revision: 0,
      expected_lifecycle_revision: 0
    }
end
