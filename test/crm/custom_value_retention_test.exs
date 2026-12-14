defmodule Crm.CustomValueRetentionTest do
  use CrmWeb.ApiCase
  import Ecto.Query
  alias Crm.Repo
  alias EhosContract.{Consumer, Event, Personal, EffectJob}
  alias EhosContract.Auth.Testing, as: Auth

  for {kind, plural, subject} <- [
        {"company", "companies", :company_custom_values},
        {"person", "people", :person},
        {"opportunity", "opportunities", :opportunity_custom_values}
      ] do
    test "#{kind} hides trash and archived values, preserves ordered history, destroys both projections and erases twice" do
      k = unquote(kind)
      t = member("editor")
      %{success: p} = Crm.DeclarationFixtures.requests("set_#{k}_custom_value", t)
      key = k <> "_id"
      id = p[key]
      record = %{key => id}
      field = p["field_id"]
      name = "crm.set_#{k}_custom_value"
      current = "crm.list_#{k}_custom_values"
      history = "crm.#{k}_custom_value_history"
      lookup = %{record_ids: id, field_id: field}
      h = %{key => id, "field_id" => field, "cursor" => "start", "limit" => 100}

      caps = [
        name,
        current,
        "crm.find_custom_field",
        "crm.edit_" <> k,
        "crm.find_" <> k,
        "crm.list_" <> unquote(plural)
      ]

      retry = Ecto.UUID.generate()

      assert [%{"status" => "never_entered", "revision" => 0, "value_json" => nil}] =
               rows(query(t, current, lookup))

      accepted(command(Auth.credential("editor", caps), name, p, retry))

      for cap <- caps do
        for restricted <- [
              Auth.credential("editor", List.delete(caps, cap)),
              Auth.credential("editor", caps, %{cap => %{key => [id]}})
            ] do
          assert command(restricted, name, p, retry).status == 403
        end
      end

      delegated = Auth.credential("editor", caps, %{}, act: %{"sub" => "delegate"})
      assert query(delegated, current, lookup).status == 403
      assert command(delegated, name, p, retry).status == 403
      accepted(command(t, name, p, retry))
      tables = ["#{k}_custom_values", "#{k}_custom_value_changes"]

      for table <- tables do
        assert [%{"$eh" => "enc1"}] =
                 Repo.all(from r in table, where: r.field_id == ^field, select: r.sealed)
      end

      [event] =
        Repo.all(
          from e in Event, where: e.type == ^("crm." <> unquote(plural) <> ".custom_value_set")
        )

      assert %{"$eh" => "enc1"} = event.payload["value_json"]
      refute inspect(event.payload) =~ "option_1"
      accepted(command(t, "crm.delete_" <> k, record))
      assert rows(query(t, current, lookup)) == []
      assert rows(query(t, history, h)) == []
      next = Map.put(p, "expected_revision", 1)
      assert command(t, name, next).status == 422
      accepted(command(t, "crm.restore_" <> k, record))

      assert [%{"revision" => 1, "lifecycle_revision" => 2, "status" => "set"}] =
               rows(query(t, current, lookup))

      assert json_response(command(t, name, next), 422)["rejected"] ==
               k <> "_custom_value_revision_current"

      second =
        Map.merge(next, %{
          "expected_lifecycle_revision" => 2,
          "value_json" => ~s|{"type":"single_choice","value":"option_2"}|
        })

      accepted(command(t, name, second))
      clear = second |> Map.delete("value_json") |> Map.put("expected_revision", 2)
      accepted(command(t, "crm.clear_#{k}_custom_value", clear))

      assert [%{"revision" => 3, "status" => "cleared", "value_json" => nil}] =
               rows(query(t, current, lookup))

      accepted(command(t, "crm.archive_custom_field", %{field_id: field, expected_version: 1}))
      assert rows(query(t, current, lookup)) == []
      assert command(t, name, Map.put(second, "expected_revision", 3)).status == 422

      assert [%{"revision" => 3, "status" => "cleared"}, %{"revision" => 2, "value_json" => v}] =
               rows(query(t, history, %{h | "limit" => 2}))

      assert v == second["value_json"]

      assert [%{"revision" => 1, "field_version" => 1, "value_json" => first}] =
               rows(query(t, history, %{h | "cursor" => "2"}))

      assert first == p["value_json"]
      accepted(command(t, "crm.delete_" <> k, record))
      accepted(command(t, "crm.destroy_" <> k, record))
      for table <- tables, do: refute(Repo.exists?(from r in table, where: r.record_id == ^id))
      assert Consumer.decode!(event).value_json == first
      jobs = Repo.all(from j in Oban.Job, where: j.worker == "EhosContract.EffectJob")

      assert Enum.any?(
               jobs,
               &String.ends_with?(
                 &1.args["effect"],
                 "erase_destroyed_" <> Atom.to_string(unquote(subject))
               )
             )

      for _ <- 1..2, job <- jobs, do: assert(EffectJob.perform(job) == :ok)
      assert %EhosContract.Erased{} = Consumer.decode!(event).value_json
      assert Personal.for_reading(Repo, [{unquote(subject), id}]) == %{}
    end
  end

  for {table, damage} <- [
        {"company_custom_values", :missing},
        {"company_custom_values", :duplicate},
        {"company_custom_value_changes", :corrupt}
      ] do
    test "a #{damage} lifecycle row without erasure blocks deletion" do
      t = member("editor")
      id = create(t, "crm.add_company", %{}, "company_id")
      marker = from r in unquote(table), where: r.record_id == ^id and r.field_id == ""
      damage_marker(marker, unquote(damage))

      assert_raise RuntimeError, "missing or invalid custom value lifecycle row", fn ->
        command(t, "crm.delete_company", %{company_id: id})
      end
    end
  end

  test "rejects the whole batch and invalid history bounds" do
    t = member("reader")
    %{success: p} = Crm.DeclarationFixtures.requests("set_company_custom_value", t)
    id = p["company_id"]
    f = p["field_id"]

    for ids <- [
          "",
          id <> "," <> id,
          id <> ",bad",
          id <> ",",
          Enum.map_join(1..101, ",", fn _ -> Ecto.UUID.generate() end)
        ] do
      assert query(t, "crm.list_company_custom_values", %{field_id: f, record_ids: ids}).status ==
               422
    end

    for {cursor, limit} <- [{"start", 0}, {"start", 101}, {"-1", 1}, {"01", 1}, {"0", 1}] do
      assert query(t, "crm.company_custom_value_history", %{
               field_id: f,
               company_id: id,
               cursor: cursor,
               limit: limit
             }).status == 422
    end
  end

  test "the six types stay sealed and out of logs, general reads and failed writes" do
    t = member("reader")
    id = create(t, "crm.add_company", %{}, "company_id")

    for {type, c, v} <- [
          {"text", "{}", ~s|"ValueCanary"|},
          {"number", ~s|{"min":0}|, "0"},
          {"money", ~s|{"currency":"EUR"}|, ~s|{"amount_micros":1,"currency_code":"EUR"}|},
          {"date", "{}", ~s|"2024-02-29"|},
          {"boolean", "{}", "false"},
          {"single_choice", ~s|{"options":[{"id":"a","label":"A"},{"id":"b","label":"B"}]}|,
           ~s|"a"|}
        ] do
      field = Ecto.UUID.generate()

      accepted(
        command(t, "crm.define_custom_field", %{
          field_id: field,
          record_kind: "company",
          key: "sample_" <> type,
          name: type,
          field_type: type,
          constraints: c,
          read_scope: "explicit_grants",
          edit_scope: "explicit_grants"
        })
      )

      json = ~s|{"type":"#{type}","value":#{v}}|

      p = %{
        company_id: id,
        field_id: field,
        expected_revision: 0,
        expected_field_version: 1,
        expected_lifecycle_revision: 0,
        value_json: json
      }

      logs =
        ExUnit.CaptureLog.capture_log([level: :debug], fn ->
          accepted(command(t, "crm.set_company_custom_value", p))

          assert [%{"status" => "set", "value_json" => ^json}] =
                   rows(
                     query(t, "crm.list_company_custom_values", %{record_ids: id, field_id: field})
                   )
        end)

      refute logs =~ "ValueCanary"
      refute query(t, "crm.find_company", %{company_id: id}).resp_body =~ "ValueCanary"

      assert [%{"$eh" => "enc1"}] =
               Repo.all(
                 from e in Event,
                   where:
                     e.type == "crm.companies.custom_value_set" and
                       e.payload["field_id"] == ^field,
                   select: e.payload["value_json"]
               )

      for table <- ~w(company_custom_values company_custom_value_changes) do
        assert [%{"$eh" => "enc1"}] =
                 Repo.all(from r in table, where: r.field_id == ^field, select: r.sealed)
      end

      Repo.update_all(from(r in "company_custom_values", where: r.field_id == ^field),
        set: [sealed: %{}]
      )

      assert rows(query(t, "crm.list_company_custom_values", %{record_ids: id, field_id: field})) ==
               []

      assert command(t, "crm.set_company_custom_value", %{p | expected_revision: 1}).status == 422
    end
  end

  defp damage_marker(marker, :duplicate) do
    id = Repo.one!(from r in marker, select: r.record_id)
    row = %{record_id: id, field_id: "", revision: 1, lifecycle_revision: 0, status: "active"}
    assert {1, _} = Repo.insert_all("company_custom_values", [row])
  end

  defp damage_marker(marker, :missing), do: assert({1, _} = Repo.delete_all(marker))

  defp damage_marker(marker, :corrupt),
    do: assert({1, _} = Repo.update_all(marker, set: [revision: 1]))
end
