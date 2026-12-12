defmodule CrmWeb.AttachmentCleanupTest do
  use CrmWeb.ApiCase

  alias Crm.Attachments.{AttachmentsTable, FileStore}
  alias Crm.{ReadModels, Repo}
  alias EhosContract.{Clock, Key, Personal, ProcessManager, Store, Subscription, Testing}

  @start ~U[2026-01-01 12:00:00Z]
  @next_day DateTime.add(@start, 1, :day)
  @due DateTime.add(@start, 30, :day)
  @manager "crm.people:process_manager:empty_trash"
  @subject "fictional-reviewer"

  setup do
    assert Repo.config()[:database] == "crm_test#{System.get_env("MIX_TEST_PARTITION")}"
    drain(@start)
    %{token: member(@subject)}
  end

  for {kind, create_command, attrs} <- [
        {:company_id, "crm.add_company", %{name: "Example"}},
        {:person_id, "crm.add_person", %{name: %{first_name: "Example"}}},
        {:opportunity_id, "crm.create_opportunity", %{name: "Example"}},
        {:note_id, "crm.create_note", %{title: "Example"}},
        {:task_id, "crm.create_task", %{title: "Example"}}
      ],
      path <- [:manual, :timer] do
    @tag kind: kind, path: path
    test "#{path} destruction matches #{kind} in active and trashed claims", c do
      field = Atom.to_string(c.kind)
      parent = String.replace_suffix(field, "_id", "")
      other = if c.kind == :company_id, do: :person_id, else: :company_id

      Clock.at(@start, fn ->
        token = member(@subject)
        id = create(token, unquote(create_command), unquote(Macro.escape(attrs)), field)
        params = %{c.kind => id}

        claims =
          for legacy <- [false, true],
              phase <- [:active, :trash],
              kind <- [c.kind, other, :calendar_event_id] do
            file = attach(token, kind, id)
            if legacy, do: forget_kind(file)
            {file, kind, phase}
          end

        accepted(command(token, "crm.delete_#{parent}", params))
        drain(@start)

        # The attachments' own timers must still be pending at the parent's deadline.
        Clock.at(@next_day, fn ->
          next_token = member(@subject)

          for {file, _, :trash} <- claims do
            accepted(command(next_token, "crm.delete_attachment", %{attachment_id: file.id}))
          end

          drain(@next_day)
          for {file, kind, phase} <- claims, do: assert_intact(file, {:ok, kind, id, phase})

          case c.path do
            :manual -> accepted(command(next_token, "crm.destroy_#{parent}", params))
            :timer -> drain(@due)
          end
        end)

        assert row(query(token, "crm.find_#{parent}", params)) == nil

        for {file, kind, phase} <- claims do
          if kind == c.kind,
            do: assert_removed(file),
            else: assert_intact(file, {:ok, kind, id, phase})
        end
      end)
    end
  end

  describe "a person with proven and unresolved files" do
    setup do
      Clock.at(@start, fn ->
        person = trash_person(member(@subject))
        missing = legacy_claim(person.file)
        assert_intact(missing, :unresolved)
        drain(@start)
        %{person: person, missing: missing}
      end)
    end

    test "expiry erases both people on the same subscription and keeps the unknown file", c do
      later = DateTime.add(@start, 1, :second)
      peer = Clock.at(later, fn -> trash_person(member(@subject)) end)
      drain(later)
      drain(DateTime.add(@due, -1, :second))

      for p <- [c.person, peer] do
        assert firings(p.id) == []
        assert_intact(p.file, {:ok, :person_id, p.id, :active})
      end

      drain(@due)
      assert_erased(c.person)
      assert firings(peer.id) == []
      drain(DateTime.add(@due, 1, :second))
      [first] = firings(c.person.id)
      [second] = firings(peer.id)
      assert first.position < second.position
      for p <- [c.person, peer], do: assert_erased(p)
      assert_intact(c.missing, :unresolved)
    end

    test "restore after expiry but before dispatch spares the person and both files", c do
      Clock.at(@due, fn ->
        assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
        accepted(command(member(@subject), "crm.restore_person", %{person_id: c.person.id}))
        drain(@due)

        assert %{"rejected" => "only_a_deleted_person"} =
                 json_response(destroy(member(@subject), c.person, Ecto.UUID.generate()), 422)

        assert_intact(c.person.file, {:ok, :person_id, c.person.id, :active})
        assert_intact(c.missing, :unresolved)
        refute erased?(c.person.id)
      end)
    end

    test "authority is checked again and a duplicate receipt never reruns cleanup", c do
      key = Ecto.UUID.generate()
      denied = EhosContract.Auth.Testing.credential(@subject, [])
      assert destroy(denied, c.person, key).status == 403
      assert_intact(c.person.file, {:ok, :person_id, c.person.id, :active})
      first = destroy(c.token, c.person, key)
      accepted(first)
      assert_intact(c.missing, :unresolved)

      # Newly available evidence would make a second destructive pass observable.
      Repo.query!("UPDATE attachments SET target_kind = 'person_id' WHERE attachment_id = $1", [
        c.missing.id
      ])

      assert destroy(denied, c.person, key).status == 403
      replay = destroy(c.token, c.person, key)

      assert json_response(replay, 200) ==
               Map.replace!(json_response(first, 200), "duplicate", true)

      drain(@due)
      assert_erased(c.person)
      assert_intact(c.missing, {:ok, :person_id, c.person.id, :active})
    end

    test "rolling back destruction restores the parent, claim and bytes together", c do
      key = Ecto.UUID.generate()

      assert {:error, :abort} =
               Repo.transaction(fn ->
                 accepted(destroy(c.token, c.person, key))
                 assert_removed(c.person.file)
                 Repo.rollback(:abort)
               end)

      assert %{"deleted_at" => at} =
               row(query(c.token, "crm.find_person", %{person_id: c.person.id}))

      assert is_binary(at)
      refute erased?(c.person.id)
      assert_intact(c.person.file, {:ok, :person_id, c.person.id, :active})
      accepted(destroy(c.token, c.person, key))
      assert_removed(c.person.file)
      assert_intact(c.missing, :unresolved)
    end
  end

  test "a rebuild cannot replay file deletion or discard current claims", %{token: token} do
    file = attach(token, :company_id, "fixture")

    assert Subscription.rebuild(Repo, "crm.attachments:read_model:attachments") ==
             {:error, :no_reset}

    assert_intact(file, {:ok, :company_id, "fixture", :active})
  end

  test "an inconsistent typed claim and excess legacy claims remain for reconciliation", %{
    token: token
  } do
    id = create(token, "crm.add_company", %{name: "Example"}, "company_id")
    owned = for _ <- 1..129, do: attach(token, :company_id, id)
    mismatch = attach(token, :company_id, id)
    Repo.query!("UPDATE attachments SET deleted = true WHERE attachment_id = $1", [mismatch.id])
    legacy = for _ <- 1..33, do: forget_kind(attach(token, :company_id, id))
    {checked, [overflow]} = legacy |> Enum.sort_by(& &1.id) |> Enum.split(32)
    accepted(command(token, "crm.delete_company", %{company_id: id}))
    accepted(command(token, "crm.destroy_company", %{company_id: id}))
    for file <- owned, do: assert_removed(file)
    for file <- checked, do: assert_removed(file)
    assert_intact(mismatch, :unresolved)
    assert_intact(overflow, {:ok, :company_id, id, :active})
  end

  defp trash_person(token) do
    id = create(token, "crm.add_person", %{name: %{first_name: "Fable"}}, "person_id")
    file = attach(token, :person_id, id)
    accepted(command(token, "crm.delete_person", %{person_id: id}))
    %{id: id, file: file}
  end

  defp destroy(token, person, key),
    do: command(token, "crm.destroy_person", %{person_id: person.id}, key)

  defp drain(at), do: assert(%{failing: []} = Testing.drain(at: at))

  defp firings(id),
    do: Store.read_stream(Repo, ProcessManager.stream(@manager, Key.join([id])), 0)

  defp assert_erased(person) do
    assert erased?(person.id)
    assert_removed(person.file)

    assert Enum.count(types(Key.stream(:person, [person.id])), &(&1 == "crm.people.destroyed")) ==
             1
  end

  defp erased?(id),
    do: MapSet.member?(Personal.erased_among(Repo, [{:person, id}]), {"person", id})

  defp assert_intact(file, expected) do
    assert AttachmentsTable.target(file.id) == expected
    assert FileStore.claimed?(file.file)
    assert FileStore.bytes(file.file) == file.bytes
  end

  defp assert_removed(file) do
    assert AttachmentsTable.target(file.id) == :gone
    refute FileStore.claimed?(file.file)
    assert FileStore.bytes(file.file) == nil
  end

  defp forget_kind(file) do
    Repo.query!("UPDATE attachments SET target_kind = NULL WHERE attachment_id = $1", [file.id])
    file
  end

  defp types(stream), do: Enum.map(Store.read_stream(Repo, stream, 0), & &1.type)

  defp attach(token, kind, id) do
    bytes = Ecto.UUID.generate()
    {:ok, file} = FileStore.store(bytes, nil)
    params = Map.put(%{file_id: file, name: "fixture"}, kind, id)
    %{id: create(token, "crm.attach_file", params, "attachment_id"), file: file, bytes: bytes}
  end

  defp legacy_claim(owned) do
    {:ok, file} = FileStore.store(owned.bytes, nil)
    id = Ecto.UUID.generate()
    table = AttachmentsTable.table()
    row = ReadModels.get(table, owned.id)
    :ok = ReadModels.put(table, %{row | attachment_id: id, file_id: file})
    assert types(Key.stream(:attachment, [id])) == []
    %{id: id, file: file, bytes: owned.bytes}
  end
end
