defmodule CrmWeb.OrganizationMetricsTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing

  @actions ~w(define_metric revise_metric activate_manual_metric set_metric_enabled restore_metric_version)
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

  defp admin(name), do: Testing.credential("manager", ["crm." <> name])
  defp run(name, p), do: command(admin(name), "crm." <> name, p, Ecto.UUID.generate())

  defp create_metric(key) do
    {id, d} = draft(key, "company", ["table"])
    accepted(activate(id, 1, 1))
    accepted(switch(id, 2, true))
    {id, d}
  end

  defp draft(key, kind, surfaces) do
    d = %{
      key: key,
      name: String.upcase(key),
      abbreviation: String.upcase(key),
      meaning: "Confirmed orders",
      record_kind: kind,
      output_type: "money",
      mode: "manual",
      aggregation: "sum",
      read_scope: "explicit_grants",
      surfaces: surfaces
    }

    id =
      create(
        admin("define_metric"),
        "crm.define_metric",
        %{metric_id: Ecto.UUID.generate(), definition: d},
        "metric_id"
      )

    {id, d}
  end

  defp activate(id, r, v),
    do:
      run("activate_manual_metric", %{
        metric_id: id,
        expected_revision: r,
        version: v,
        confirmed: true,
        effective_date: "2026-12-01"
      })

  defp switch(id, r, enabled),
    do: run("set_metric_enabled", %{metric_id: id, expected_revision: r, enabled: enabled})

  defp revise(id, r, d),
    do: accepted(run("revise_metric", %{metric_id: id, expected_revision: r, definition: d}))

  defp find(id), do: row(query(ordinary(), "crm.find_metric", %{metric_id: id}))

  defp definition(columns),
    do:
      Jason.encode!(%{
        "version" => 1,
        "columns" => ["name" | columns],
        "sort" => "name",
        "dir" => "asc",
        "filter" => nil
      })

  defp publish(id),
    do:
      create(
        ordinary(),
        "crm.publish_workspace_view",
        %{kind: "company", definition: definition(["metric:" <> id])},
        "workspace_view_id"
      )

  defp status(id, expected) do
    assert row(query(admin("metric_dependencies"), "crm.metric_dependencies", %{metric_id: id})) ==
             %{"metric_id" => id, "status" => expected}
  end

  defp blocked(id, r, v) do
    n = count()

    assert json_response(activate(id, r, v), 422) == %{
             "rejected" => "resolved_metric_dependencies"
           }

    assert count() == n
  end

  for action <- [:repair, :withdraw, :erase] do
    test "only author #{action} releases the current reference, including after replay" do
      {id, d} = create_metric("abv")
      {other, independent} = create_metric("arr")
      view = publish(id)
      status(id, "blocked")
      status(other, "clear")
      revise(id, 3, %{d | name: "Updated"})
      accepted(activate(id, 4, 2))
      revise(id, 5, %{d | surfaces: ["detail"]})
      before = find(id)

      assert %{
               "version" => 2,
               "revision" => 6,
               "definition" => %{"name" => "Updated"},
               "enabled" => true
             } = before

      p = %{workspace_view_id: view, expected_revision: 1}
      n = count()

      assert command(Testing.credential("author", []), "crm.withdraw_workspace_view", p).status ==
               403

      assert command(member("manager"), "crm.withdraw_workspace_view", p).status == 422
      assert count() == n
      blocked(id, 6, 3)
      assert find(id) == before
      revise(other, 3, %{independent | surfaces: ["detail"]})
      accepted(activate(other, 4, 2))
      accepted(switch(id, 6, false))
      assert find(id) == nil
      assert find(other)["enabled"]
      status(id, "blocked")
      blocked(id, 7, 3)
      accepted(switch(id, 7, true))
      assert find(id)["version"] == 2
      release(unquote(action), p)
      status(id, "clear")
      accepted(activate(id, 8, 3))

      for model <- ~w(metrics metric_history metric_references) do
        EhosContract.Subscription.register!(Crm.Repo)
        key = "crm.organization_metrics:read_model:" <> model
        assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
        assert %{failing: []} = EhosContract.Testing.drain(only: [key])
      end

      assert %{
               "version" => 3,
               "revision" => 9,
               "enabled" => true,
               "definition" => %{"surfaces" => ["detail"]}
             } = find(id)

      status(id, "clear")

      accepted(
        run("restore_metric_version", %{metric_id: id, expected_revision: 9, source_version: 1})
      )

      assert find(id)["version"] == 3

      assert row(query(member("manager"), "crm.find_metric", %{metric_id: id, version: 4}))[
               "source_version"
             ] == 1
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

  test "an unreadable source overrides even a known reference but never delays disabling" do
    {id, d} = create_metric("abv")
    publish(id)
    other = publish(id)
    revise(id, 3, d)

    Crm.Repo.query!("UPDATE workspace_views SET sealed = '{}' WHERE workspace_view_id = $1", [
      other
    ])

    status(id, "blocked")
    blocked(id, 4, 2)
    accepted(switch(id, 4, false))
    n = count()

    assert json_response(switch(id, 5, true), 422) == %{
             "rejected" => "resolved_metric_dependencies"
           }

    assert count() == n
    Crm.Repo.query!("DELETE FROM workspace_views WHERE workspace_view_id = $1", [other])
    blocked(id, 5, 2)
    key = "crm.workspace_directory_views:read_model:workspace_views"
    EhosContract.Subscription.register!(Crm.Repo)
    assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
    blocked(id, 5, 2)
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    accepted(switch(id, 5, true))
  end

  @company ~w(crm.find_metric crm.list_companies crm.find_company)
  @opportunity ~w(crm.find_metric crm.list_opportunities crm.find_opportunity)

  for {kind, grants, other} <- [
        {"company", @company, @opportunity},
        {"opportunity", @opportunity, @company}
      ] do
    test "readers limited to #{kind} cannot distinguish hidden metrics or versions from missing IDs" do
      grants = unquote(grants)
      reader = Testing.credential("reader", grants)
      other = Testing.credential("other", unquote(other))
      settings = Testing.credential("manager", ["crm.define_metric", "crm.list_metrics" | grants])
      {id, definition} = draft("orders", unquote(kind), ["detail"])
      n = count()

      for hidden <- [id, Ecto.UUID.generate(), "malformed"] do
        assert_hidden(reader, hidden)
        assert find(hidden) == nil
      end

      assert_hidden(settings, id, [nil, 2])
      assert lookup(settings, id, 1)["version"] == 1
      assert count() == n
      accepted(activate(id, 1, 1))
      assert_hidden(reader, id)
      accepted(switch(id, 2, true))
      revise(id, 3, %{definition | name: "Pending"})
      assert_hidden(other, id)

      assert_hidden(reader, id, [0, 2, 3, "bad", "9223372036854775808", String.duplicate("1", 21)])

      assert_hidden(Testing.credential("manager", ["crm.define_metric" | unquote(other)]), id)
      assert lookup(settings, id, 2)["definition"]["name"] == "Pending"
      assert lookup(reader, id, nil) == lookup(reader, id, 1)
      assert lookup(reader, id, 1)["definition"]["name"] == definition.name

      for grant <- grants do
        dimension = if grant == "crm.find_metric", do: "metric_id", else: unquote(kind) <> "_id"
        assert_hidden(Testing.credential("reader", grants -- [grant]), id)
        assert_hidden(Testing.credential("reader", grants, %{grant => %{dimension => [id]}}), id)
      end

      accepted(activate(id, 4, 2))
      assert_hidden(reader, id, [1])
      assert lookup(reader, id, nil)["version"] == 2
      accepted(switch(id, 5, false))
      assert_hidden(reader, id)
      assert lookup(settings, id, 1)["version"] == 1
      assert lookup(ordinary(), id, 2) == nil
      assert count() == n + 5
    end
  end

  defp lookup(token, id, version), do: row(probe(token, id, version))

  defp probe(token, id, version) do
    params = if version, do: %{metric_id: id, version: version}, else: %{metric_id: id}
    query(token, "crm.find_metric", params)
  end

  defp assert_hidden(token, id, versions \\ [nil, 1, 2, "bad"]) do
    for version <- versions do
      assert json_response(probe(token, id, version), 403) == %{"refused" => "missing_capability"}
    end
  end

  test "metric, record and view permissions do not substitute for each other" do
    {id, _} = create_metric("arr")
    view = publish(id)

    for {name, p} <- [
          {"crm.find_metric", %{metric_id: id, version: 1}},
          {"crm.list_metrics", %{record_kind: "company", page: 1, page_size: 10}}
        ] do
      grants = [name, "crm.list_companies", "crm.find_company"]

      for grant <- grants,
          token <- [
            Testing.credential("reader", grants -- [grant]),
            Testing.credential("reader", grants, %{grant => %{"company_id" => ["one"]}})
          ] do
        assert query(token, name, p).status == 403
      end

      assert query(Testing.credential("reader", grants), name, p).status == 200
    end

    p = %{workspace_view_id: view}

    grants =
      ~w(crm.page_companies crm.list_companies crm.find_company crm.find_workspace_view crm.find_metric)

    for grant <- grants do
      response =
        query(Testing.credential("reader", grants -- [grant]), "crm.find_workspace_view", p)

      refute response.resp_body =~ id
    end

    assert row(query(Testing.credential("reader", grants), "crm.find_workspace_view", p))[
             "definition"
           ] =~ id

    for kind <- ["company", "person"] do
      t =
        Testing.credential("reader", [
          "crm.publish_workspace_view" | grants -- ["crm.find_metric"]
        ])

      assert command(
               t,
               "crm.publish_workspace_view",
               %{kind: kind, definition: definition(["metric:" <> id])},
               Ecto.UUID.generate()
             ).status == 422
    end
  end

  for enabled <- ~w(abv arr) do
    test "an installation can select only #{enabled} without copying customer revenue" do
      key = unquote(enabled)
      {id, d} = create_metric(key)
      {other, _} = create_metric(if(key == "abv", do: "arr", else: "abv"))
      accepted(switch(other, 3, false))
      revise(id, 3, %{d | name: "Pending"})
      list = %{record_kind: "company", page: 1, page_size: 1}

      assert [%{"metric_id" => ^id, "version" => 1, "definition" => %{"key" => ^key}}] =
               rows(query(ordinary(), "crm.list_metrics", list))

      assert rows(query(ordinary(), "crm.list_metrics", %{list | page: 2})) == []
      assert row(query(ordinary(), "crm.find_metric", %{metric_id: id, version: 2})) == nil

      assert query(admin("define_metric"), "crm.metric_dependencies", %{metric_id: id}).status ==
               403

      assert find(other) == nil

      for bad <- [
            %{d | key: "annual_revenue", abbreviation: "REV"},
            %{d | key: "another"},
            %{d | key: "custom", name: "Customer annual revenue", abbreviation: "REV"}
          ] do
        assert json_response(
                 run("define_metric", %{metric_id: Ecto.UUID.generate(), definition: bad}),
                 422
               ) == %{"rejected" => "valid_metric_definition"}
      end
    end
  end

  test "a retried activation cannot change date or bypass confirmation" do
    f = Crm.DeclarationFixtures.requests("activate_manual_metric", ordinary())
    t = admin("activate_manual_metric")
    key = Ecto.UUID.generate()
    accepted(command(t, "crm.activate_manual_metric", f.success, key))
    n = count()

    for changed <- [%{f.success | confirmed: false}, %{f.success | effective_date: "2026-10-10"}] do
      assert command(t, "crm.activate_manual_metric", changed, key).status == 409
    end

    assert count() == n
  end

  test "debug request and SQL logs exclude schema text on write, read and retry" do
    p = Crm.DeclarationFixtures.requests("define_metric", ordinary()).success
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    p = %{
      p
      | definition: %{
          p.definition
          | name: "MetricCanary",
            meaning: "MeaningCanary",
            key: "key_canary"
        }
    }

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        key = Ecto.UUID.generate()
        accepted(command(admin("define_metric"), "crm.define_metric", p, key))
        accepted(command(admin("define_metric"), "crm.define_metric", p, key))

        assert row(
                 query(member("manager"), "crm.find_metric", %{metric_id: p.metric_id, version: 1})
               )["definition"]["name"] == p.definition.name
      end)

    assert log =~ "ehos_contract_auth_decisions"

    for marker <- [p.definition.key, p.definition.name, p.definition.meaning],
        do: refute(String.contains?(log, marker), "metric metadata in debug output")
  end
end
