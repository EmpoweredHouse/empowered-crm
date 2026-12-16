defmodule Crm.IndustryApiTest do
  use CrmWeb.ApiCase
  alias Crm.DeclarationFixtures

  @read "crm.get_industry_tree"
  @writes ~w(crm.add_industry crm.rename_industry crm.move_industry crm.archive_industry crm.restore_industry)
  setup do
    {:ok, admin: credential("admin", [@read | @writes])}
  end

  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)
  defp tree(token), do: row(query(token, @read, %{}))

  defp request(token, action, attrs) do
    params = Map.merge(%{tree_id: "directory", expected_version: tree(token)["version"]}, attrs)
    command(token, "crm.#{action}_industry", params, Ecto.UUID.generate())
  end

  defp add(token, name, parent \\ nil) do
    accepted(request(token, "add", %{name: name, parent_id: parent}))
    hd(tree(token)["industries"])["industry_id"]
  end

  defp refused(conn, reason), do: assert(json_response(conn, 422) == %{"rejected" => reason})

  for {action, rules} <- [
        add: ~w(canonical_industry_tree unique_sibling_name bounded_industry_count),
        rename: ~w(current_tree_version active_industry valid_industry_name),
        restore: ~w(active_industry_parent archived_industry),
        move: ~w(acyclic_industry_tree bounded_industry_depth)
      ],
      rule <- rules do
    test "#{action} rejects #{rule} without appending", %{admin: admin} do
      name = unquote("#{action}_industry")
      rule = unquote(rule)

      input =
        DeclarationFixtures.refusal(name, rule, credential("reader", [@read])).refusals[rule]

      before = count()
      refused(command(admin, "crm." <> name, input, Ecto.UUID.generate()), rule)
      assert count() == before
    end
  end

  test "an ordinary reader cannot reuse a previously authorized submission", %{admin: admin} do
    member = credential("admin", [@read])
    assert tree(member) == %{"tree_id" => "directory", "version" => 0, "industries" => []}
    params = %{tree_id: "directory", expected_version: 0, name: "Manufacturing"}
    key = Ecto.UUID.generate()
    before = count()
    for _ <- 1..2, do: accepted(command(admin, "crm.add_industry", params, key))

    for action <- @writes do
      assert command(member, action, params, key).status == 403
    end

    for token <- [
          credential("admin", @writes, %{}, act: %{"sub" => "other"}),
          credential("admin", @writes, %{"crm.add_industry" => %{"tree_id" => ["directory"]}})
        ] do
      assert command(token, "crm.add_industry", params, key).status == 403
    end

    assert count() == before + 1
    assert tree(member)["version"] == 1
    assert query(credential("admin", @writes), @read, %{}).status == 403
    assert query(member, "crm.list_companies", %{}).status == 403
  end

  test "every edit refuses an older directory version before changing any branch", %{admin: token} do
    id = add(token, "Manufacturing")
    archived = add(token, "Archived")
    accepted(request(token, "archive", %{industry_id: archived}))
    before = count()

    for {op, attrs} <- [
          {"add", %{name: "New"}},
          {"rename", %{industry_id: id, name: "Other"}},
          {"move", %{industry_id: id}},
          {"archive", %{industry_id: id}},
          {"restore", %{industry_id: archived}}
        ] do
      refused(request(token, op, Map.put(attrs, :expected_version, 2)), "current_tree_version")
    end

    assert count() == before
  end

  test "depth counts archived descendants and sibling uniqueness follows a move", %{admin: t} do
    ids = Enum.scan(1..8, nil, fn i, parent -> add(t, "Level #{i}", parent) end)
    a = add(t, "Branch")
    b = add(t, "Leaf", a)
    add(t, " branch ", hd(ids))
    accepted(request(t, "archive", %{industry_id: b}))
    before = count()

    for {parent, rule} <- [
          {a, "acyclic_industry_tree"},
          {"missing", "active_industry_parent"},
          {hd(ids), "unique_sibling_name"},
          {Enum.at(ids, 6), "bounded_industry_depth"}
        ] do
      refused(request(t, "move", %{industry_id: a, parent_id: parent}), rule)
    end

    refused(
      request(t, "add", %{name: "Ninth", parent_id: List.last(ids)}),
      "bounded_industry_depth"
    )

    assert count() == before
  end

  test "only active descendants are archived and replay preserves every edge and ID", %{admin: t} do
    root = add(t, "Manufacturing")
    a = add(t, "Medicine")
    b = add(t, "Generic", a)
    c = add(t, "Other", a)
    accepted(request(t, "rename", %{industry_id: a, name: " Pharmaceutical "}))
    accepted(request(t, "move", %{industry_id: a, parent_id: root}))
    accepted(request(t, "archive", %{industry_id: c}))
    accepted(request(t, "archive", %{industry_id: root}))
    import Ecto.Query

    assert [^root, ^a, ^b] =
             Crm.Repo.one(
               from e in EhosContract.Event,
                 where: e.contract == "crm.industries",
                 order_by: [desc: e.position],
                 limit: 1,
                 select: e.payload
             )["affected_ids"]

    accepted(request(t, "restore", %{industry_id: root}))
    accepted(request(t, "restore", %{industry_id: a}))
    expected = tree(t)
    assert expected["version"] == 10

    assert [
             %{"industry_id" => ^c, "archived" => true, "parent_id" => ^a},
             %{"industry_id" => ^b, "archived" => true, "parent_id" => ^a},
             %{
               "industry_id" => ^a,
               "archived" => false,
               "name" => "Pharmaceutical",
               "parent_id" => ^root
             },
             %{"industry_id" => ^root, "archived" => false}
           ] = expected["industries"]

    EhosContract.Subscription.register!(Crm.Repo)
    key = "crm.industries:read_model:industry_directory"
    assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    assert tree(t) == expected
  end
end
