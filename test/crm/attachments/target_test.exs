defmodule Crm.Attachments.TargetTest do
  use CrmWeb.ApiCase

  alias Crm.Attachments.{Attachment, AttachmentsTable, FileStore, Target}
  alias Crm.Contracts.Attachments
  alias Crm.{ReadModels, Repo}
  alias EhosContract.{Codec, Key, Model, Store}

  setup do
    assert Repo.config()[:database] == "crm_test#{System.get_env("MIX_TEST_PARTITION")}"
    %{token: member("synthetic-member")}
  end

  test "each kind survives a collision and two read-only passes on typed and old rows", %{
    token: token
  } do
    id = create(token, "crm.add_company", %{name: "Synthetic"}, "company_id")
    kinds = [:company_id, :person_id, :opportunity_id, :note_id, :task_id, :calendar_event_id]
    assert Attachment.targets() == kinds
    fixtures = for kind <- kinds, do: {kind, attach(token, kind, id)}
    {:ok, spare} = FileStore.store("unclaimed", nil)

    for {kind, {aid, _}} <- fixtures do
      assert stored_kind(aid) == Atom.to_string(kind)
      refute Map.has_key?(projected(aid), :target_kind)
    end

    for legacy <- [false, true] do
      if legacy do
        for {_, {aid, _}} <- fixtures, do: legacy_insert(aid)
      end

      expected = for {kind, {aid, _}} <- fixtures, kind != :calendar_event_id, do: aid
      listed = rows(query(token, "crm.attachments_of_record", %{record_id: id}))
      assert Enum.sort(Enum.map(listed, & &1["attachment_id"])) == Enum.sort(expected)

      before = snapshot(fixtures, spare)

      for _ <- 1..2 do
        assert_reads(if(legacy, do: 12, else: 6), fn ->
          for {kind, {aid, _}} <- fixtures do
            assert AttachmentsTable.target(aid) == {:ok, kind, id, :active}
          end
        end)

        for {kind, {_, file}} <- fixtures do
          assert FileStore.claimed?(file)
          assert FileStore.bytes(file) == Atom.to_string(kind)
        end

        assert snapshot(fixtures, spare) == before
      end
    end
  end

  test "rename, trash and restore preserve the column and the exact legacy origin", %{
    token: token
  } do
    for legacy <- [false, true] do
      {id, file} = attach(token, :calendar_event_id, "missing")
      if legacy, do: legacy_insert(id)
      expected = if legacy, do: nil, else: "calendar_event_id"

      for {action, phase} <- [
            {"rename", :active},
            {"delete", :trash},
            {"restore", :active},
            {"delete", :trash}
          ] do
        params =
          if action == "rename", do: %{attachment_id: id, name: "new"}, else: %{attachment_id: id}

        accepted(command(token, "crm.#{action}_attachment", params))
        assert stored_kind(id) == expected
        assert AttachmentsTable.target(id) == {:ok, :calendar_event_id, "missing", phase}
        assert FileStore.claimed?(file)
      end

      stale = projected(id)
      accepted(command(token, "crm.destroy_attachment", %{attachment_id: id}))
      assert Target.recover(stale, history(id)) == :unresolved
      assert AttachmentsTable.target(id) == :gone
      refute FileStore.claimed?(file)
      assert FileStore.bytes(file) == nil
    end
  end

  test "an active child stream alone cannot revive a destroyed parent's claim", %{token: token} do
    company = create(token, "crm.add_company", %{name: "Synthetic"}, "company_id")
    {id, _} = attach(token, :company_id, company)
    legacy_insert(id)
    accepted(command(token, "crm.delete_company", %{company_id: company}))
    accepted(command(token, "crm.destroy_company", %{company_id: company}))
    assert [%{type: "crm.attachments.attached"}] = history(id)
    assert AttachmentsTable.target(id) == :gone
  end

  test "a scenario given needs no stream and duplicate delivery cannot undo trash", %{
    token: token
  } do
    {id, _} = attach(token, :task_id, "same")
    [origin] = history(id)
    {Attachments, declaration} = Model.declaring(Attachments, :attached)
    {:ok, attrs} = Codec.decode(declaration.fields, origin.payload, Codec.values(Crm.Domain))
    event = struct!(Attachments.Events.Attached, attrs)
    event = %{event | __meta__: %{occurred_at: origin.occurred_at, actor: origin.actor}}
    accepted(command(token, "crm.delete_attachment", %{attachment_id: id}))
    before = projected(id)
    assert :ok == AttachmentsTable.attached(event)
    assert projected(id) == before
    assert AttachmentsTable.target(id) == {:ok, :task_id, "same", :trash}

    given = %{event | attachment_id: "scenario", file_id: "scenario-file"}
    assert :ok == AttachmentsTable.attached(given)
    assert history("scenario") == []
    assert AttachmentsTable.target("scenario") == {:ok, :task_id, "same", :active}

    ambiguous = %{
      given
      | company_id: given.task_id,
        attachment_id: "ambiguous",
        file_id: "another-file"
    }

    assert :ok == AttachmentsTable.attached(ambiguous)
    assert stored_kind("ambiguous") == nil
    assert AttachmentsTable.target("ambiguous") == :unresolved

    legacy_insert("scenario")
    assert AttachmentsTable.target("scenario") == :unresolved
  end

  test "the API refuses empty IDs but accepts whitespace without classifying it", %{token: token} do
    {:ok, file} = FileStore.store("empty", nil)

    conn =
      command(
        token,
        "crm.attach_file",
        %{file_id: file, name: "fixture", task_id: ""},
        Ecto.UUID.generate()
      )

    assert conn.status == 422
    {id, _} = attach(token, :task_id, "  ")
    assert stored_kind(id) == nil
    assert projected(id).record_id == "  "
    assert AttachmentsTable.target(id) == :unresolved
  end

  test "absent, ambiguous, malformed, incompatible and mismatched evidence cannot classify a row",
       %{token: token} do
    {aid, _} = attach(token, :company_id, "same")
    row = projected(aid)
    [origin] = history(aid)
    assert Target.recover(row, [origin]) == {:ok, :company_id, "same", :active}
    assert Target.recover(row, history(Ecto.UUID.generate())) == :unresolved
    assert Target.recover(%{row | deleted_at: ~U[2026-01-01 09:00:00Z]}, [origin]) == :unresolved

    for changes <- [
          %{"company_id" => nil},
          %{"company_id" => ""},
          %{"company_id" => " "},
          %{"company_id" => false},
          %{"calendar_event_id" => "same"},
          %{"calendar_event_id" => "other"},
          %{"company_id" => "other"},
          %{"attachment_id" => "other"},
          %{"file_id" => "other"},
          %{"size" => 999},
          %{"future_id" => "also-same"}
        ] do
      changed = %{origin | payload: Map.merge(origin.payload, changes)}
      assert Target.recover(row, [changed]) == :unresolved
    end

    for events <- [
          [],
          [origin, %{origin | stream_version: 2}],
          [%{origin | stream_version: 2}],
          [%{origin | stream_id: "other"}],
          [%{origin | contract: "other"}],
          [%{origin | schema_version: 2}],
          [%{origin | type: "crm.attachments.renamed"}],
          [origin, %{origin | type: "crm.attachments.restored", stream_version: 2}],
          [origin, %{origin | type: "crm.attachments.deleted", stream_version: 3}]
        ] do
      assert Target.recover(row, events) == :unresolved
    end
  end

  test "the database rejects any other target field", %{token: token} do
    {id, _} = attach(token, :task_id, "same")

    assert {:error,
            %Postgrex.Error{
              postgres: %{code: :check_violation, constraint: "attachments_target_kind"}
            }} =
             Repo.query(
               "UPDATE attachments SET target_kind = 'future_id' WHERE attachment_id = $1",
               [id]
             )
  end

  test "physical claim mismatches stay unresolved on both paths", %{token: token} do
    for legacy <- [true, false], column <- ["file_id", "record_id", "deleted"] do
      {id, _} = attach(token, :person_id, "same")
      if legacy, do: legacy_insert(id)
      changed = if column == "deleted", do: true, else: Ecto.UUID.generate()
      Repo.query!("UPDATE attachments SET #{column} = $1 WHERE attachment_id = $2", [changed, id])
      assert AttachmentsTable.target(id) == :unresolved
      assert row(query(token, "crm.find_attachment", %{attachment_id: id})) == nil
      assert rows(query(token, "crm.attachments_of_record", %{record_id: "same"})) == []
    end
  end

  test "legacy lookup refuses a stream beyond its limit even with a valid prefix", %{token: token} do
    {id, _} = attach(token, :note_id, "same")
    legacy_insert(id)

    for n <- 2..256 do
      accepted(command(token, "crm.rename_attachment", %{attachment_id: id, name: "name-#{n}"}))
    end

    assert AttachmentsTable.target(id) == {:ok, :note_id, "same", :active}
    accepted(command(token, "crm.rename_attachment", %{attachment_id: id, name: "last"}))
    assert AttachmentsTable.target(id) == :unresolved
  end

  @spec observe(list(), map(), map(), {pid(), reference()}) :: :ok
  def observe(_, _, %{query: query}, {pid, ref}) when pid == self() do
    send(pid, {ref, String.starts_with?(query, "SELECT ")})
    :ok
  end

  def observe(_, _, _, _), do: :ok

  defp assert_reads(count, fun) do
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(ref, event, &__MODULE__.observe/4, {self(), ref})

    try do
      fun.()
      for _ <- 1..count, do: assert_received({^ref, true})
      refute_received {^ref, _}
    after
      :telemetry.detach(ref)
    end
  end

  defp legacy_insert(id) do
    row = projected(id)
    :ok = ReadModels.delete(AttachmentsTable.table(), id)
    :ok = ReadModels.put(AttachmentsTable.table(), row)
    assert stored_kind(id) == nil
  end

  defp stored_kind(id) do
    [[kind]] =
      Repo.query!("SELECT target_kind FROM attachments WHERE attachment_id = $1", [id]).rows

    kind
  end

  defp snapshot(fixtures, spare) do
    {FileStore.bytes(spare), FileStore.claimed?(spare),
     for {_, {id, file}} <- fixtures do
       {stored_kind(id), projected(id), history(id), FileStore.bytes(file), FileStore.info(file),
        FileStore.claimed?(file)}
     end}
  end

  defp projected(id), do: ReadModels.get(AttachmentsTable.table(), id)
  defp history(id), do: Store.read_stream(Repo, Key.stream(:attachment, [id]), 0)

  defp attach(token, kind, id) do
    {:ok, file} = FileStore.store(Atom.to_string(kind), nil)
    params = Map.put(%{file_id: file, name: "fixture"}, kind, id)
    {create(token, "crm.attach_file", params, "attachment_id"), file}
  end
end
