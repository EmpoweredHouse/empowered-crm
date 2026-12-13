defmodule Crm.Contracts.ImportEvidenceTest do
  use Crm.DataCase, async: false

  alias Crm.Contracts.ImportEvidence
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

  defp attempts do
    alias ImportEvidence.Events
    common = %{attempt_id: "attempt-1", connected_account_id: "account-1", owner_id: "owner-1"}

    completion =
      Map.merge(common, %{
        verified_source_position: 2,
        observation_count: 1,
        manifest_digest: String.duplicate("a", 64)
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

    [
      {:mail_import_attempt, :mail_sync, :calendar_sync,
       [
         struct!(Events.MailRevisionObserved, mail),
         struct!(Events.MailImportCompleted, completion)
       ]},
      {:calendar_import_attempt, :calendar_sync, :mail_sync,
       [
         struct!(Events.CalendarRevisionObserved, meeting),
         struct!(Events.CalendarImportCompleted, completion)
       ]}
    ]
  end
end

defmodule Crm.Contracts.ImportEvidenceScenariosTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.ImportEvidence
end
