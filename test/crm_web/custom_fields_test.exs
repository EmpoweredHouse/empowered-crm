defmodule CrmWeb.CustomFieldsTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing
  @actions ~w(define_custom_field revise_custom_field archive_custom_field)
  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)

  defp ordinary do
    grants =
      for contract <- contracts(),
          {name, cap} <- EhosContract.Model.capabilities(contract),
          "crm.member" in cap.roles,
          do: name

    Testing.credential("author", grants)
  end

  for action <- @actions do
    test "#{action} rejects unauthorized and invalid changes without appending" do
      name = unquote(action)
      action = "crm." <> name
      token = Testing.credential("admin", [action])
      member = ordinary()
      f = Crm.DeclarationFixtures.requests(name, member)
      n = count()
      assert command(member, action, f.success, Ecto.UUID.generate()).status == 403

      for {reason, params} <- f.refusals do
        assert json_response(command(token, action, params, Ecto.UUID.generate()), 422) == %{
                 "rejected" => reason
               }

        assert count() == n
      end

      key = Ecto.UUID.generate()
      accepted(command(token, action, f.success, key))
      accepted(command(token, action, f.success, key))
      assert count() == n + 1
    end
  end

  @define "crm.define_custom_field"
  @archive "crm.archive_custom_field"
  @find "crm.find_custom_field"
  @list "crm.list_custom_fields"
  @check "crm.custom_field_dependencies"
  @publish "crm.publish_workspace_view"
  @reads ~w(crm.list_companies crm.find_company)
  defp admin(action), do: Testing.credential("manager", [action])

  defp params(type, config, kind) do
    id = Ecto.UUID.generate()

    %{
      field_id: id,
      key: "tier_" <> String.replace(id, "-", ""),
      name: "Tier " <> id,
      record_kind: kind,
      field_type: type,
      constraints: Jason.encode!(config),
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants"
    }
  end

  defp seed do
    p = params("text", %{max_length: 60}, "company")
    create(admin(@define), @define, p, "field_id")
  end

  defp definition(columns),
    do:
      Jason.encode!(%{
        "version" => 1,
        "columns" => ["name" | columns],
        "sort" => "name",
        "dir" => "asc",
        "filter" => nil
      })

  defp publication(id), do: %{kind: "company", definition: definition(["custom:" <> id])}
  defp publish(id), do: create(ordinary(), @publish, publication(id), "workspace_view_id")

  defp archive(id),
    do:
      command(
        admin(@archive),
        @archive,
        %{field_id: id, expected_version: 1},
        Ecto.UUID.generate()
      )

  defp status(id, expected),
    do:
      assert(
        row(query(admin(@check), @check, %{field_id: id})) == %{
          "field_id" => id,
          "status" => expected
        }
      )

  defp rebuild(key) do
    EhosContract.Subscription.register!(Crm.Repo)
    assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
  end

  test "all six field formats validate through credentials, excluding invalid and duplicate keys" do
    for {type, good, bad} <- [
          {"number", %{min: 0, max: 2}, %{min: 3, max: 1}},
          {"date", %{min: "2025-01-01"}, %{max: "2025-02-29"}},
          {"money", %{currency: "EUR", min: 0}, %{currency: "Euro"}},
          {"boolean", %{}, %{default: false}},
          {"text", %{max_length: 15}, %{max_length: -1}},
          {"single_choice", %{options: [%{id: "a", label: "One"}, %{id: "b", label: "Two"}]},
           %{options: [%{id: "a", label: "One"}, %{id: "a", label: "Two"}]}}
        ] do
      p = params(type, good, "opportunity")

      for invalid <- [Jason.encode!(bad), "null", "{", ~s|{"min":1,"min":2}|] do
        assert json_response(
                 command(
                   admin(@define),
                   @define,
                   %{p | constraints: invalid},
                   Ecto.UUID.generate()
                 ),
                 422
               ) == %{"rejected" => "valid_field_constraints"}
      end

      assert create(admin(@define), @define, p, "field_id") == p.field_id
      assert row(query(ordinary(), @find, %{field_id: p.field_id}))["field_type"] == type
    end
  end

  test "only current, unrestricted grants reveal current and historical definitions" do
    id = seed()
    accepted(archive(id))

    for model <- ~w(custom_fields custom_field_versions field_dependencies),
        do: rebuild("crm.custom_fields:read_model:" <> model)

    n = count()

    for {action, p} <- [
          {@find, %{field_id: id, version: 1}},
          {@list, %{record_kind: "company", cursor: "start", status: "archived", limit: 2}}
        ] do
      grants = [action | @reads]
      full = Testing.credential("reader", grants)
      assert query(full, action, p).status == 200

      for grant <- grants do
        for token <- [
              Testing.credential("reader", grants -- [grant]),
              Testing.credential("reader", grants, %{grant => %{"company_id" => ["one"]}})
            ] do
          response = query(token, action, p)
          assert response.status == 403
          refute response.resp_body =~ id
        end
      end

      assert query(full, action, p).status == 200
    end

    assert row(query(ordinary(), @find, %{field_id: id, version: 1}))["status"] == "active"
    assert row(query(ordinary(), @find, %{field_id: id}))["status"] == "archived"
    assert row(query(ordinary(), @find, %{field_id: Ecto.UUID.generate()})) == nil
    assert count() == n
  end

  test "catalogue uses bounded keyset pages" do
    ids = Enum.sort(for _ <- 1..3, do: seed())

    list = fn cursor, n ->
      rows(
        query(ordinary(), @list, %{
          record_kind: "company",
          status: "active",
          cursor: cursor,
          limit: n
        })
      )
      |> Enum.map(& &1["field_id"])
    end

    assert list.("start", 2) == Enum.take(ids, 2)
    assert list.(Enum.at(ids, 1), 2) == Enum.drop(ids, 2)
    assert list.("start", 101) == []
    assert list.("invalid", 2) == []
  end

  for action <- [:repair, :withdraw, :erase] do
    test "lost author rights keep archive blocked until #{action}" do
      id = seed()
      view = publish(id)
      status(id, "blocked")
      params = %{workspace_view_id: view, expected_revision: 1}
      n = count()

      assert command(Testing.credential("author", []), "crm.withdraw_workspace_view", params).status ==
               403

      assert command(member("other"), "crm.withdraw_workspace_view", params).status == 422
      assert archive(id).status == 422
      assert count() == n
      release(unquote(action), params)
      status(id, "clear")
      rebuild("crm.workspace_directory_views:read_model:workspace_views")
      status(id, "clear")
      accepted(archive(id))

      assert command(member("reader"), @publish, publication(id), Ecto.UUID.generate()).status ==
               422
    end
  end

  defp release(:erase, _),
    do:
      assert(
        {:ok, :erased} =
          EhosContract.erase(:workspace_member, "author",
            actor: EhosContract.Actor.system(:mail_sync)
          )
      )

  defp release(:repair, p),
    do:
      accepted(
        command(ordinary(), "crm.revise_workspace_view", Map.put(p, :definition, definition([])))
      )

  defp release(:withdraw, p), do: accepted(command(ordinary(), "crm.withdraw_workspace_view", p))

  test "missing, lagging or unreadable projections cannot prove absence" do
    id = seed()
    view = publish(seed())
    status(id, "clear")
    key = "crm.workspace_directory_views:read_model:workspace_views"
    EhosContract.Subscription.register!(Crm.Repo)
    assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
    assert archive(id).status == 422
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    status(id, "clear")

    Crm.Repo.query!("UPDATE workspace_views SET sealed = '{}' WHERE workspace_view_id = $1", [
      view
    ])

    status(id, "blocked")
    assert archive(id).status == 422
    Crm.Repo.query!("DELETE FROM workspace_views WHERE workspace_view_id = $1", [view])
    assert archive(id).status == 422
    rebuild(key)
    accepted(archive(id))
  end

  test "simultaneous publish and archive cannot both succeed" do
    id = seed()
    token = ordinary()
    n = count()

    tasks =
      for f <- [
            fn -> archive(id) end,
            fn -> command(token, @publish, publication(id), Ecto.UUID.generate()) end
          ],
          do:
            Task.async(fn ->
              receive do
                :go -> f.().status
              end
            end)

    Enum.each(tasks, &send(&1.pid, :go))
    assert Enum.sort(Task.await_many(tasks)) == [200, 422]
    assert count() == n + 1
  end

  test "a duplicate key cannot be rebound to changed configuration or used with revoked grants" do
    p = params("text", %{}, "company")
    key = Ecto.UUID.generate()
    accepted(command(admin(@define), @define, p, key))
    n = count()
    assert command(admin(@define), @define, %{p | name: "Changed"}, key).status == 409
    assert command(Testing.credential("manager", []), @define, p, key).status == 403
    assert json_response(command(admin(@define), @define, p, key), 200)["duplicate"]
    assert count() == n
  end

  test "debug request and SQL logs exclude schema text on write, read and retry" do
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    p =
      Map.merge(params("text", %{}, "company"), %{
        name: "FieldCanary",
        description: "HelpCanary",
        key: "key_canary"
      })

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        key = Ecto.UUID.generate()
        accepted(command(admin(@define), @define, p, key))
        accepted(command(admin(@define), @define, p, key))
        assert row(query(ordinary(), @find, %{field_id: p.field_id}))["name"] == p.name
      end)

    assert log =~ "ehos_contract_auth_decisions"
    assert log =~ "POST /api/commands/crm.define_custom_field"

    for marker <- [p.name, p.description, p.key, String.downcase(p.name)],
        do: refute(String.contains?(log, marker), "field metadata in debug output")
  end

  test "an opaque column cannot be a label, operand, filter, sort or foreign key" do
    id = seed()
    p = publication(id)
    json = Jason.decode!(p.definition)
    reference = "custom:" <> id

    for changes <- [
          %{"columns" => ["name", reference, "Field label"]},
          %{"columns" => ["name", reference, reference]},
          %{"label" => "Field label"},
          %{"filter" => %{"field" => reference, "op" => "unknown"}},
          %{"sort" => reference},
          %{"value" => 1},
          %{"columns" => ["name", "custom:not-an-id"]}
        ] do
      body = %{p | definition: Jason.encode!(Map.merge(json, changes))}

      assert json_response(command(ordinary(), @publish, body, Ecto.UUID.generate()), 422) == %{
               "rejected" => "workspace_view_definition_is_safe"
             }
    end

    assert command(ordinary(), @publish, %{p | kind: "person"}, Ecto.UUID.generate()).status ==
             422

    for missing <- [@find, "crm.page_companies" | @reads] do
      grants = [@find, @publish, "crm.page_companies" | @reads] -- [missing]

      assert command(Testing.credential("author", grants), @publish, p, Ecto.UUID.generate()).status ==
               422
    end

    view = publish(id)

    for table <- [
          "workspace_views",
          "ehos_contract_events WHERE contract='crm.workspace_directory_views'"
        ] do
      refute inspect(Crm.Repo.query!("SELECT * FROM " <> table).rows, limit: :infinity) =~
               reference
    end

    find = "crm.find_workspace_view"
    q = %{workspace_view_id: view}

    assert query(Testing.credential("reader", [find, "crm.page_companies" | @reads]), find, q).status ==
             403

    assert row(query(ordinary(), find, q))["definition"] == p.definition

    assert command(
             Testing.credential("scoped", [@archive], %{@archive => %{"field_id" => [id]}}),
             @archive,
             %{field_id: id, expected_version: 1}
           ).status == 403

    assert query(ordinary(), @check, %{field_id: id}).status == 403
  end

  test "reserved keys and normalized names survive archive and legacy fields cannot be overwritten" do
    a = params("boolean", %{}, "company") |> Map.put(:name, "Straße   Region")
    id = create(admin(@define), @define, a, "field_id")
    accepted(archive(id))
    b = params("boolean", %{}, "company")

    for {p, reason} <- [
          {%{b | key: a.key}, "unique_field_key"},
          {%{b | key: "name"}, "unique_field_key"},
          {%{b | name: " STRASSE Region "}, "unique_field_name"}
        ] do
      assert json_response(command(admin(@define), @define, p, Ecto.UUID.generate()), 422) == %{
               "rejected" => reason
             }
    end

    assert command(
             admin(@define),
             @define,
             Map.put(b, :name_available, true),
             Ecto.UUID.generate()
           ).status == 422

    accepted(
      command(
        admin(@define),
        @define,
        %{b | record_kind: "person", key: a.key, name: a.name},
        Ecto.UUID.generate()
      )
    )
  end
end
