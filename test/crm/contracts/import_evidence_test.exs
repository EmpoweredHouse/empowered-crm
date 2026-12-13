defmodule Crm.Contracts.ImportEvidenceTest do
  use Crm.DataCase, async: false

  alias Crm.Contracts.{Accounts, Calendar, ImportEvidence, Messages}
  alias EhosContract.{Actor, Consumer, Erased, Key, Lifecycle, Model, Store}

  test "only the channel's importer records evidence and no credential can grant it" do
    assert Model.capabilities(ImportEvidence) == %{}

    member =
      Actor.credential(
        "member-1",
        ~w(crm.mail_revision_observed crm.mail_import_completed
                                            crm.calendar_revision_observed crm.calendar_import_completed)
      )

    for {unit, sync, other, events} <- attempts() do
      for event <- events do
        for name <- [other, :workflow, :mailer, :recipient] do
          assert {:error, :not_declared} =
                   EhosContract.record(ImportEvidence, event, actor: Actor.system(name))
        end

        assert {:error, :missing_capability} =
                 EhosContract.record(ImportEvidence, event, actor: member)

        assert {:ok, _} = EhosContract.record(ImportEvidence, event, actor: Actor.system(sync))
      end

      rows = Store.read_stream(Repo, Key.stream(unit, ["attempt-1"]))
      assert Enum.map(rows, &%{Consumer.decode!(&1) | __meta__: nil}) == events
      assert Enum.map(rows, & &1.actor) == ["system:#{sync}", "system:#{sync}"]
    end

    for {unit, id} <- [
          message: "message-1",
          calendar_event: "meeting-1",
          connected_account: "account-1",
          verified_mailbox: "account-1",
          verified_calendar: "account-1"
        ] do
      assert Store.read_stream(Repo, Key.stream(unit, [id])) == []
    end
  end

  test "both attempts can complete empty or after multiple observations, with no later transitions" do
    model = Model.fetch(ImportEvidence)
    assert model.commands == []
    assert model.queries == []
    assert model.publishes == []
    assert [%{name: :import_eligibility, projects: projects}] = model.read_models

    assert Enum.sort(projects) ==
             ~w(calendar_import_completed calendar_revision_observed mail_import_completed mail_revision_observed)a

    for {name, observation, completion} <- [
          {:mail_import_attempt, :mail_revision_observed, :mail_import_completed},
          {:calendar_import_attempt, :calendar_revision_observed, :calendar_import_completed}
        ] do
      lifecycle = Enum.find(model.units, &(&1.name == name)).lifecycle
      assert Lifecycle.allowed(lifecycle, nil, completion) == {:moved, :completed}
      assert Lifecycle.allowed(lifecycle, nil, observation) == {:moved, :observing}
      assert Lifecycle.allowed(lifecycle, :observing, observation) == {:moved, :observing}
      assert Lifecycle.allowed(lifecycle, :observing, completion) == {:moved, :completed}
      assert Lifecycle.moves(lifecycle, :completed, [observation, completion]) == []
    end
  end

  test "one private row per global observation points back to its exact item and owner" do
    [row] = Model.fetch(ImportEvidence).read_models
    assert row.key == [:observation_position]

    fields =
      Map.new(row.fields, fn field ->
        {field.name,
         {field.type, Map.get(field, :refers_to), field.optional, field.subject, field.personal}}
      end)

    assert fields == %{
             observation_position: {:integer, nil, false, nil, nil},
             completion_position: {:integer, nil, true, nil, nil},
             channel: {{:enum, [:mail, :calendar]}, nil, false, nil, nil},
             connected_account_id: {:id, :connected_account, false, nil, nil},
             attempt_id: {:id, nil, false, nil, nil},
             message_id: {:id, :message, true, nil, nil},
             calendar_event_id: {:id, :calendar_event, true, nil, nil},
             owner_id: {:id, nil, false, :workspace_member, nil},
             revision_position: {:integer, nil, false, nil, :owner_id}
           }
  end

  test "completion examples hash only their own ordered opaque references" do
    scenarios = Model.fetch(ImportEvidence).scenarios

    completions =
      Enum.filter(
        scenarios,
        &(&1.trigger.name in [:mail_import_completed, :calendar_import_completed])
      )

    for scenario <- completions do
      completion = scenario.trigger.data
      assert completion.observation_count == length(scenario.given)

      references =
        for %{event: kind, data: observation} <- scenario.given do
          assert observation.attempt_id == completion.attempt_id
          assert observation.connected_account_id == completion.connected_account_id
          assert observation.owner_id == completion.owner_id
          manifest_entry(kind, observation)
        end

      assert completion.manifest_digest == digest(references)
    end

    assert Enum.sort(Enum.map(completions, & &1.trigger.data.observation_count)) == [0, 1, 2]
  end

  test "a retry observes the identical revision in a new stream and closes only that stream" do
    positions =
      for {unit, sync, _, [example, completion]} <- attempts() do
        actor = Actor.system(sync)
        {source, revision} = record_source_and_item(sync, example)
        observation = %{example | revision_position: revision}
        retry = %{observation | attempt_id: "attempt-2"}

        kind =
          if sync == :mail_sync, do: :mail_revision_observed, else: :calendar_revision_observed

        close = %{
          completion
          | attempt_id: retry.attempt_id,
            verified_source_position: source,
            manifest_digest: digest([manifest_entry(kind, retry)])
        }

        for event <- [observation, retry, close] do
          assert {:ok, _} = EhosContract.record(ImportEvidence, event, actor: actor)
        end

        [first] = Store.read_stream(Repo, Key.stream(unit, [observation.attempt_id]))
        [second, last] = Store.read_stream(Repo, Key.stream(unit, [retry.attempt_id]))
        assert source < revision and revision < first.position
        assert first.stream_version == second.stream_version
        assert [^second] = Store.read_all(Repo, second.position - 1, 1)
        assert [^last] = Store.read_all(Repo, last.position - 1, 1)
        assert first.position < second.position and second.position < last.position
        assert %{Consumer.decode!(first) | __meta__: nil, attempt_id: retry.attempt_id} == retry
        assert %{Consumer.decode!(second) | __meta__: nil} == retry
        assert %{Consumer.decode!(last) | __meta__: nil} == close
        [first.position, second.position, last.position]
      end

    assert length(Enum.uniq(List.flatten(positions))) == 6
  end

  test "erasing the sender removes exchange evidence and erasing the owner removes manifest evidence" do
    for {unit, sync, _, events} <- attempts() do
      for event <- events do
        assert {:ok, _} = EhosContract.record(ImportEvidence, event, actor: Actor.system(sync))
      end

      [observation, completion] = Store.read_stream(Repo, Key.stream(unit, ["attempt-1"]))
      assert %{"revision_position" => %{"$eh" => "enc1"}} = observation.payload
      assert %{"manifest_digest" => %{"$eh" => "enc1"}} = completion.payload
    end

    actor = Actor.system(:mail_sync)
    assert {:ok, :erased} = EhosContract.erase(:correspondent, "sender-1", actor: actor)
    [mail, _] = Store.read_stream(Repo, Key.stream(:mail_import_attempt, ["attempt-1"]))
    sender = %Erased{subject: :correspondent, id: "sender-1"}

    assert %{direction: ^sender, provenance: ^sender, exchanged_at: ^sender} =
             Consumer.decode!(mail)

    assert {:ok, :erased} = EhosContract.erase(:workspace_member, "owner-1", actor: actor)
    owner = %Erased{subject: :workspace_member, id: "owner-1"}

    for unit <- [:mail_import_attempt, :calendar_import_attempt] do
      [observation, completion] = Store.read_stream(Repo, Key.stream(unit, ["attempt-1"]))
      assert %{revision_position: ^owner} = Consumer.decode!(observation)

      assert %{
               verified_source_position: ^owner,
               observation_count: ^owner,
               manifest_digest: ^owner
             } =
               Consumer.decode!(completion)
    end
  end

  defp record_source_and_item(:mail_sync, mail) do
    item = %Messages.Events.EmailImported{
      message_id: mail.message_id,
      message_thread_id: "thread-1",
      connected_account_id: mail.connected_account_id,
      direction: mail.direction,
      header_message_id: "header-1",
      sender_id: mail.sender_id,
      received_at: mail.exchanged_at,
      participants: []
    }

    record_positions(Accounts.Events.MailSourceVerified, mail, Messages, item, :mail_sync)
  end

  defp record_source_and_item(:calendar_sync, meeting) do
    item = %Calendar.Events.MeetingImported{
      calendar_event_id: meeting.calendar_event_id,
      connected_account_id: meeting.connected_account_id,
      organizer_id: "organizer-1",
      starts_at: ~U[2026-12-10 11:00:00Z],
      ends_at: ~U[2026-12-10 12:00:00Z],
      full_day: false,
      participants: []
    }

    record_positions(
      Accounts.Events.CalendarSourceVerified,
      meeting,
      Calendar,
      item,
      :calendar_sync
    )
  end

  defp record_positions(module, observation, contract, item, sync) do
    proof =
      struct!(module,
        connected_account_id: observation.connected_account_id,
        owner_id: observation.owner_id,
        provider: :microsoft,
        issuer: "tenant-1",
        resource_id: "resource-1"
      )

    actor = Actor.system(sync)
    assert {:ok, source} = EhosContract.record(Accounts, proof, actor: actor)
    assert {:ok, revision} = EhosContract.record(contract, item, actor: actor)
    {source.position, revision.position}
  end

  defp manifest_entry(:mail_revision_observed, data), do: reference(1, data, data.message_id)

  defp manifest_entry(:calendar_revision_observed, data),
    do: reference(2, data, data.calendar_event_id)

  defp reference(channel, data, item) do
    ids =
      for id <- [data.attempt_id, data.connected_account_id, item],
          do: <<byte_size(id)::32, id::binary>>

    [<<channel>>, ids, <<data.revision_position::64>>]
  end

  defp digest(entries), do: Base.encode16(:crypto.hash(:sha256, entries), case: :lower)

  defp attempts do
    alias ImportEvidence.Events
    common = %{attempt_id: "attempt-1", connected_account_id: "account-1", owner_id: "owner-1"}

    completion =
      Map.merge(common, %{
        verified_source_position: 2,
        observation_count: 1
      })

    mail =
      Map.merge(common, %{
        message_id: "message-1",
        revision_position: 4,
        sender_id: "sender-1",
        direction: :outgoing,
        provenance: :outlook_sent_date_time,
        exchanged_at: ~U[2026-12-10 11:00:00Z]
      })

    meeting = Map.merge(common, %{calendar_event_id: "meeting-1", revision_position: 5})

    mail_digest = digest([manifest_entry(:mail_revision_observed, mail)])
    calendar_digest = digest([manifest_entry(:calendar_revision_observed, meeting)])

    [
      {:mail_import_attempt, :mail_sync, :calendar_sync,
       [
         struct!(Events.MailRevisionObserved, mail),
         struct!(Events.MailImportCompleted, Map.put(completion, :manifest_digest, mail_digest))
       ]},
      {:calendar_import_attempt, :calendar_sync, :mail_sync,
       [
         struct!(Events.CalendarRevisionObserved, meeting),
         struct!(
           Events.CalendarImportCompleted,
           Map.put(completion, :manifest_digest, calendar_digest)
         )
       ]}
    ]
  end
end

defmodule Crm.Contracts.ImportEvidenceScenariosTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.ImportEvidence
end
