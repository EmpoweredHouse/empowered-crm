defmodule CrmWeb.FormulaPolicyTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing
  alias Crm.DeclarationFixtures, as: Fixtures
  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)
  defp request("crm.find_metric_formula" = action, token, p), do: query(token, action, p)
  defp request(action, token, p), do: command(token, action, p, Ecto.UUID.generate())

  for name <- ~w(save_metric_formula activate_metric_formula find_metric_formula) do
    test "#{name} requires the action and each direct source grant" do
      name = unquote(name)
      f = Fixtures.requests(name, nil)
      n = count()
      action = "crm." <> name
      grants = [action | f.read_grants]

      for g <- grants do
        assert request(action, Testing.credential("manager", grants -- [g]), f.success).status ==
                 403

        assert count() == n
      end

      response = request(action, Testing.credential("manager", grants), f.success)
      accepted(response)

      if name == "find_metric_formula" do
        assert Map.take(row(response), Map.keys(f.expected)) == f.expected
        assert count() == n
      else
        assert count() == n + 1
      end
    end
  end

  for rule <-
        ~w(formula_metric_only valid_formula_package current_formula_review passing_formula_examples available_formula_inputs permitted_formula_activation) do
    test "#{rule} refuses without an append" do
      rule = unquote(rule)

      name =
        if rule in ~w(formula_metric_only valid_formula_package),
          do: "save_metric_formula",
          else: "activate_metric_formula"

      f = Fixtures.refusal(name, rule, nil)
      n = count()
      action = "crm." <> name
      token = Testing.credential("manager", [action | f.read_grants])
      assert json_response(request(action, token, f.refusals[rule]), 422) == %{"rejected" => rule}
      assert count() == n
    end
  end

  defp write(action, p), do: request("crm." <> action, member("manager"), p)

  defp read(id, v),
    do: row(query(member("manager"), "crm.find_metric_formula", %{metric_id: id, version: v}))

  defp setup_draft do
    f = Fixtures.requests("save_metric_formula", nil)
    p = f.success
    accepted(write("save_metric_formula", p))
    [field] = Crm.Metrics.Package.ids(p.formula_json)
    {p.metric_id, %{field_id: field, expected_version: 1}, read(p.metric_id, 1)}
  end

  defp activate(f),
    do:
      write("activate_metric_formula", %{
        metric_id: f["metric_id"],
        version: f["version"],
        expected_revision: f["revision"],
        review_digest: f["review_digest"],
        confirmed: true,
        effective_date: "2026-12-01"
      })

  test "archive winning before activation invalidates every subsequent review" do
    {id, field, f} = setup_draft()
    accepted(write("archive_custom_field", field))
    assert read(id, 1)["validation_status"] == "unavailable"
    assert json_response(activate(f), 422) == %{"rejected" => "available_formula_inputs"}
    assert read(id, 1)["revision"] == 2
  end

  test "replay keeps dependencies through disable and failed replacement, releasing only on activation" do
    {id, field, f} = setup_draft()
    accepted(activate(f))
    assert read(id, 1)["enabled"] == false

    for model <- ~w(metric_formula_history metric_formula_dependencies metric_history metrics) do
      EhosContract.Subscription.register!(Crm.Repo)
      key = "crm.organization_metrics:read_model:" <> model
      assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
      assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    end

    assert write("archive_custom_field", field).status == 422
    accepted(write("set_metric_enabled", %{metric_id: id, expected_revision: 3, enabled: true}))
    accepted(write("set_metric_enabled", %{metric_id: id, expected_revision: 4, enabled: false}))
    assert write("archive_custom_field", field).status == 422
    accepted(write("set_metric_enabled", %{metric_id: id, expected_revision: 5, enabled: true}))

    accepted(
      write("revise_metric", %{metric_id: id, expected_revision: 6, definition: f["definition"]})
    )

    accepted(
      write("save_metric_formula", %{
        metric_id: id,
        version: 2,
        expected_revision: 7,
        formula_json: Crm.Metrics.Package.template("bookings")
      })
    )

    candidate = read(id, 2)
    assert activate(Map.put(candidate, "review_digest", "wrong")).status == 422
    assert activate(f).status == 422
    assert write("archive_custom_field", field).status == 422
    assert %{"active_version" => 1, "revision" => 8, "enabled" => true} = read(id, 1)
    accepted(activate(candidate))
    assert %{"active_version" => 2, "revision" => 9, "enabled" => true} = read(id, 2)

    assert %{"version" => 2, "revision" => 9} =
             row(query(member("manager"), "crm.find_metric", %{metric_id: id}))

    accepted(
      write("restore_metric_version", %{metric_id: id, source_version: 1, expected_revision: 9})
    )

    assert %{"version" => 3, "source_version" => 1, "active_version" => 2} =
             row(query(member("manager"), "crm.find_metric", %{metric_id: id, version: 3}))

    accepted(write("archive_custom_field", field))
    assert read(id, 1)["validation_status"] == "unavailable"
    assert read(id, 2)["validation_status"] == "passing"
  end

  test "unsaved previews recheck every grant, including fields in unselected branches" do
    f = Fixtures.requests("save_metric_formula", nil)
    p = f.success
    pkg = Jason.decode!(p.formula_json)
    root = Jason.decode!(pkg["expression"])["root"]

    branch = %{
      op: "if",
      args: [%{unit: "boolean", value: true}, %{unit: "EUR", value: "0"}, root]
    }

    bytes = Jason.encode!(%{pkg | "expression" => Jason.encode!(%{format: "v1", root: branch})})

    preview = fn token ->
      {:ok, actor} = EhosContract.Auth.verify(token)
      Crm.Metrics.Review.preview(actor, p.metric_id, 1, 1, bytes)
    end

    n = count()
    grants = ["crm.save_metric_formula" | f.read_grants]

    for g <- grants do
      assert preview.(Testing.credential("manager", grants -- [g])) == :unavailable

      assert preview.(Testing.credential("manager", grants, %{g => %{"company_id" => ["one"]}})) ==
               :unavailable
    end

    assert {:ok, %{passed: false}} = preview.(Testing.credential("manager", grants))
    assert count() == n
    [id] = Crm.Metrics.Package.ids(bytes)
    accepted(write("archive_custom_field", %{field_id: id, expected_version: 1}))
    assert preview.(Testing.credential("manager", grants)) == :unavailable
  end

  test "a source revision never delays disable but prevents re-enabling" do
    {id, field, f} = setup_draft()
    accepted(activate(f))
    accepted(write("set_metric_enabled", %{metric_id: id, expected_revision: 3, enabled: true}))

    accepted(
      write(
        "revise_custom_field",
        Map.merge(field, %{
          name: "Revised term",
          constraints: "{}",
          read_scope: "explicit_grants",
          edit_scope: "explicit_grants"
        })
      )
    )

    action = "crm.set_metric_enabled"

    accepted(
      request(action, Testing.credential("manager", [action]), %{
        metric_id: id,
        expected_revision: 4,
        enabled: false
      })
    )

    assert write("set_metric_enabled", %{metric_id: id, expected_revision: 5, enabled: true}).status ==
             422

    assert read(id, 1)["enabled"] == false
    assert write("archive_custom_field", %{field | expected_version: 2}).status == 422
  end
end
