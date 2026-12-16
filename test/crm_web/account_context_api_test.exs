defmodule CrmWeb.AccountContextApiTest do
  use CrmWeb.ApiCase
  import Ecto.Query
  alias Crm.Repo
  alias EhosContract.{Clock, Consumer, EffectJob, Event, Personal, Testing}
  alias EhosContract.Auth.Testing, as: Auth
  @read ~w(crm.find_account_context crm.find_company)
  @actions [
    {"crm.set_account_brief", %{brief: "RenewalCanary"}},
    {"crm.set_account_tags", %{tags: ["RetailCanary"]}},
    {"crm.set_account_rating", %{rating: 4}},
    {"crm.clear_account_rating", %{}}
  ]

  setup do
    token = member("editor")
    id = create(token, "crm.add_company", %{name: "Example"}, "company_id")
    %{token: token, id: id, params: %{company_id: id, expected_revision: 0}}
  end

  defp context(token, id), do: row(query(token, "crm.find_account_context", %{company_id: id}))

  defp denied(grants, name),
    do: [
      Auth.credential("editor", grants -- [name]),
      Auth.credential("editor", grants, %{name => %{}}),
      Auth.credential("editor", grants, %{name => %{"company_id" => ["other"]}})
    ]

  defp count, do: Repo.aggregate(Event, :count)

  for {action, fields} <- @actions do
    test "#{action} rechecks grants even for a duplicate and refuses stale changes", %{
      params: params
    } do
      action = unquote(action)
      input = Map.merge(params, unquote(Macro.escape(fields)))
      key = Ecto.UUID.generate()
      token = Auth.credential("editor", [action])
      before = count()
      assert command(token, action, Map.put(input, :revision_current, true)).status == 422

      for attempt <- [false, true] do
        for restricted <- denied([action], action) do
          assert command(restricted, action, input, key).status == 403
        end

        assert json_response(command(token, action, input, key), 200)["duplicate"] == attempt
      end

      assert json_response(command(token, action, input), 422)["rejected"] ==
               "current_account_field_revision"

      assert count() == before + 1
    end
  end

  test "independent revisions, structural limits, case folding and unchanged legacy rows", %{
    token: t,
    id: id,
    params: p
  } do
    legacy = fn ->
      {row(query(t, "crm.find_company", %{company_id: id})),
       rows(query(t, "crm.list_companies", %{}))}
    end

    initial = legacy.()

    assert %{
             "brief" => "",
             "rating" => nil,
             "tags" => [],
             "brief_revision" => 0,
             "rating_revision" => 0,
             "tags_revision" => 0
           } = context(t, id)

    before = count()

    for invalid <- [%{tags: [nil]}, %{tags: [4]}, %{tags: "Retail"}] do
      assert command(t, "crm.set_account_tags", Map.merge(p, invalid)).status == 422
    end

    for rating <- [1.5, "5", nil] do
      assert command(t, "crm.set_account_rating", Map.put(p, :rating, rating)).status == 422
    end

    for {action, fields, rule} <- [
          {"brief", %{brief: String.duplicate("ó", 2001)}, "valid_account_brief"},
          {"rating", %{rating: 0}, "valid_account_rating"},
          {"rating", %{rating: 6}, "valid_account_rating"},
          {"tags", %{tags: ["  "]}, "valid_account_tags"},
          {"tags", %{tags: [String.duplicate("a", 41)]}, "valid_account_tags"},
          {"tags", %{tags: Enum.map(1..21, &to_string/1)}, "valid_account_tags"}
        ] do
      assert json_response(command(t, "crm.set_account_" <> action, Map.merge(p, fields)), 422)[
               "rejected"
             ] == rule
    end

    assert count() == before
    labels = ["Straße", String.duplicate("ą", 40) | Enum.map(1..18, &to_string/1)]

    accepted(
      command(t, "crm.set_account_tags", Map.put(p, :tags, [" Straße ", "STRASSE" | tl(labels)]))
    )

    accepted(command(t, "crm.set_account_rating", Map.put(p, :rating, 5)))
    brief = String.duplicate("é", 2000)
    accepted(command(t, "crm.set_account_brief", Map.put(p, :brief, brief)))
    assert %{"brief" => ^brief, "tags" => ^labels, "rating" => 5} = context(t, id)
    assert legacy.() == initial

    for grant <- @read, restricted <- denied(@read, grant) do
      assert query(restricted, "crm.find_account_context", %{company_id: id}).status == 403
    end

    for {action, fields} <- [
          {"crm.set_account_brief", %{brief: ""}},
          {"crm.set_account_tags", %{tags: []}},
          {"crm.clear_account_rating", %{}}
        ] do
      accepted(command(t, action, Map.merge(%{p | expected_revision: 1}, fields)))
    end

    assert %{
             "brief" => "",
             "rating" => nil,
             "tags" => [],
             "brief_revision" => 2,
             "rating_revision" => 2,
             "tags_revision" => 2
           } = context(t, id)
  end

  defp key?(id),
    do:
      Repo.exists?(
        from k in "ehos_contract_subject_keys",
          where: k.subject_type == "company_account_context" and k.subject_id == ^id
      )

  defp events(id),
    do:
      Repo.all(
        from e in Event,
          where: fragment("?->>'company_id' = ?", e.payload, ^id),
          order_by: e.position
      )

  defp sealed(id),
    do:
      Repo.one(
        from c in "account_contexts", where: c.company_id == ^id, select: {c.brief, c.tags}
      )

  defp fill(t, p) do
    for {action, fields} <- Enum.take(@actions, 3),
        do: accepted(command(t, action, Map.merge(p, fields)))
  end

  test "unreadable text hides the context and blocks every matching revision until replay", %{
    token: t,
    id: id,
    params: p
  } do
    fill(t, p)
    saved = context(t, id)
    {brief, tags} = sealed(id)
    before = count()

    for {field, changes} <- [
          {"brief", [brief: nil, tags: nil]},
          {"brief", [brief: nil, tags: tags]},
          {"tags", [brief: brief, tags: nil]},
          {"brief", [brief: %{brief | "d" => "InvalidCanary!"}, tags: tags]},
          {"brief", [brief: tags, tags: brief]},
          {"tags", [brief: brief, tags: %{"junk" => "InvalidCanary"}]}
        ] do
      damage(id, changes)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert context(t, id) == nil

          for {action, fields} <- @actions do
            input = Map.merge(%{p | expected_revision: 1}, fields)

            assert json_response(command(t, action, input), 422)["rejected"] ==
                     "current_account_field_revision"
          end
        end)

      assert log =~ "Unreadable account context company_id=#{id} field=#{field}"
      for marker <- ["Canary", brief["d"], tags["d"]], do: refute(String.contains?(log, marker))
      assert count() == before
    end

    key = "crm.companies:read_model:account_contexts"
    EhosContract.Subscription.register!(Repo)
    assert :ok = EhosContract.Subscription.rebuild(Repo, key)
    assert %{failing: []} = Testing.drain(only: [key])
    assert context(t, id) == saved

    accepted(
      command(t, "crm.set_account_brief", %{company_id: id, expected_revision: 1, brief: ""})
    )

    assert %{"brief" => "", "brief_revision" => 2, "tags_revision" => 1} = context(t, id)
  end

  test "unknown key versions remain key store failures for reads and revision checks", %{
    token: t,
    id: id,
    params: p
  } do
    fill(t, p)
    {brief, _} = sealed(id)
    damage(id, brief: %{brief | "k" => brief["k"] + 1})
    before = count()

    assert_raise ArgumentError, ~r/data key .* is missing/, fn ->
      Crm.Companies.AccountContexts.find(id)
    end

    assert_raise ArgumentError, ~r/data key .* is missing/, fn ->
      Crm.Companies.AccountContexts.current?(:set_account_rating, %{p | expected_revision: 1})
    end

    assert count() == before
  end

  defp damage(id, changes) do
    assert {1, _} =
             Repo.update_all(
               from(c in "account_contexts", where: c.company_id == ^id),
               [set: changes],
               log: false,
               telemetry_event: nil
             )
  end

  test "destroy removes the row first, then erases only this key, even on redelivery", %{
    token: t,
    id: id,
    params: p
  } do
    other = create(t, "crm.add_company", %{}, "company_id")
    fill(t, %{p | company_id: other})
    fill(t, Map.put(p, :subject_id, other))
    assert {%{"$eh" => "enc1"} = brief, %{"$eh" => "enc1"} = tags} = sealed(id)
    [_, b, g, r] = events(id)
    assert %{"subject_id" => ^id, "brief" => %{"$eh" => "enc1"}} = b.payload
    assert %{"subject_id" => ^id, "tags" => %{"$eh" => "enc1"}} = g.payload
    refute b.payload["brief"] == brief
    refute g.payload["tags"] == tags
    assert Consumer.decode!(b).brief == "RenewalCanary"
    assert Consumer.decode!(g).tags == ["RetailCanary"]
    original = context(t, id)
    accepted(command(t, "crm.delete_company", %{company_id: id}))
    assert context(t, id) == nil
    assert key?(id)

    for {action, fields} <- @actions do
      assert json_response(
               command(t, action, Map.merge(%{p | expected_revision: 1}, fields)),
               422
             )["rejected"] == "only_an_active_company"
    end

    accepted(command(t, "crm.restore_company", %{company_id: id}))
    assert context(t, id) == original
    accepted(command(t, "crm.delete_company", %{company_id: id}))
    accepted(command(t, "crm.destroy_company", %{company_id: id}))
    assert sealed(id) == nil
    assert key?(id)

    job =
      Repo.one!(
        from j in Oban.Job,
          where:
            j.worker == "EhosContract.EffectJob" and
              j.args["effect"] == "crm.companies:effect:erase_destroyed_account_context"
      )

    assert job.args["effect"] == "crm.companies:effect:erase_destroyed_account_context"
    assert job.args["event_id"] == List.last(events(id)).id

    assert Repo.exists?(
             from j in Oban.Job,
               where:
                 j.args["effect"] == "crm.bookings:effect:erase_destroyed_booking_evidence" and
                   j.args["event_id"] == ^job.args["event_id"]
           )

    assert %{success: 3, failure: 0} = Oban.drain_queue(queue: :events)
    refute key?(id)
    before = count()
    assert EffectJob.perform(job) == :ok
    assert count() == before
    assert %EhosContract.Erased{} = Consumer.decode!(b).brief
    assert %EhosContract.Erased{} = Consumer.decode!(g).tags
    assert Consumer.decode!(r).rating == 4
    assert context(t, other)["brief"] == "RenewalCanary"
    assert :ok = Crm.Companies.AccountContexts.forget(:company_account_context, id)
    assert :ok = Crm.Companies.AccountContexts.forget(:company_account_context, id)
    assert context(t, other)["tags"] == ["RetailCanary"]
    assert key?(other)
  end

  test "timer erases both text and never-written subjects", %{token: t, id: id, params: p} do
    now = Clock.now()
    assert %{failing: []} = Testing.drain(at: now)
    other = create(t, "crm.add_company", %{}, "company_id")
    fill(t, p)

    Clock.at(now, fn ->
      for company <- [id, other],
          do: accepted(command(t, "crm.delete_company", %{company_id: company}))
    end)

    assert %{failing: []} = Testing.drain(at: DateTime.add(now, 29, :day))
    assert key?(id)
    refute key?(other)
    assert %{failing: []} = Testing.drain(at: DateTime.add(now, 30, :day))

    for company <- [id, other] do
      refute key?(company)
      assert sealed(company) == nil
      assert MapSet.size(Personal.erased_among(Repo, [{:company_account_context, company}])) == 1
    end
  end

  test "account edits stay out of workflow inputs, search and timeline", %{
    token: t,
    id: id,
    params: p
  } do
    timeline = fn -> rows(query(t, "crm.timeline", %{record_id: id})) end
    assert %{failing: []} = Testing.drain()
    initial = timeline.()
    fill(t, p)
    assert %{failing: []} = Testing.drain()
    assert timeline.() == initial
    refute "crm.find_account_context" in Crm.Dashboards.Lists.names()

    for field <- ~w(brief rating tags),
        do: refute(field in Crm.Dashboards.Lists.groupable("crm.list_companies"))

    for term <- ["RenewalCanary", "RetailCanary"] do
      assert rows(query(t, "crm.search_companies", %{term: term, page: 1})) == []
    end

    for {name, _} <- @actions do
      assert {:error, "not_allowed"} = Crm.Workflows.Calls.command(name, %{}, "key")
    end

    assert {:error, "not_allowed"} = Crm.Workflows.Calls.query("crm.find_account_context", %{})
  end

  test "debug request and SQL logs omit account values on success and refusal", %{
    token: t,
    id: id,
    params: p
  } do
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        fill(t, p)
        assert context(t, id)["rating"] == 4

        for {name, fields} <- Enum.take(@actions, 3) do
          params = Map.merge(p, fields)
          assert command(t, name, params).status == 422
          assert command(Auth.credential("denied", []), name, params).status == 403
        end

        assert command(t, "crm.set_account_rating", Map.put(p, :rating, 987_654_321)).status ==
                 422
      end)

    assert log =~ "POST /api/commands/crm.set_account_brief"
    assert log =~ "ehos_contract_auth_decisions"

    for marker <- [
          "RenewalCanary",
          "RetailCanary",
          "987654321",
          ~s("rating" => 4),
          "rating: 4",
          ~s(SET "rating")
        ] do
      refute String.contains?(log, marker), "account value in log"
    end
  end
end
