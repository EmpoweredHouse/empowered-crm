defmodule Crm.Workflows.RunnerTest do
  use CrmWeb.ConnCase, async: false
  use Oban.Testing, repo: Crm.Repo
  use EhosContract.Auth.Testing

  import Ecto.Query

  alias CrmWeb.ContractCall
  alias EhosContract.Actor

  @tim Actor.credential("member-tim", CrmWeb.LiveCase.member_capabilities())

  defp cmd(name, input) do
    {:ok, receipt} = ContractCall.command(@tim, name, input)
    receipt.identity
  end

  defp workflow(trigger, steps) do
    %{workflow_id: w} = cmd("crm.create_workflow", %{name: "Follow up"})
    %{version_id: v} = cmd("crm.draft_version", %{workflow_id: w, trigger: trigger, steps: steps})
    cmd("crm.activate_workflow", %{version_id: v})
    {w, v}
  end

  defp runs(w), do: ContractCall.rows(@tim, "crm.runs_of_workflow", %{workflow_id: w})
  defp tasks, do: ContractCall.rows(@tim, "crm.list_tasks")

  defp run_jobs do
    EhosContract.Testing.drain()
    Oban.drain_queue(queue: :workflows, with_scheduled: true, with_recursion: true)
  end

  test "a company added starts a run that creates a task linked to it" do
    {w, _v} =
      workflow(%{kind: :record_event, event: "company.added"}, [
        %{
          kind: :create_record,
          capability: "crm.create_task",
          input: ~s({"title": "Call {{trigger.record_id}}"})
        },
        %{
          kind: :create_record,
          capability: "crm.link_task",
          input: ~s({"task_id": "{{steps.0.id}}", "company_id": "{{trigger.record_id}}"})
        }
      ])

    perform_job(Crm.Workflows.Triggers, %{})

    Crm.Repo.update_all("workflow_cursors",
      set: [position: DateTime.add(DateTime.utc_now(), -60)]
    )

    %{company_id: company} = cmd("crm.add_company", %{name: "Airbnb"})
    EhosContract.Testing.drain()
    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()

    assert [
             %{
               status: :completed,
               trigger: :record_event,
               steps: ["0 create_record: ran", "1 create_record: ran"]
             }
           ] = runs(w)

    assert [%{title: "Call " <> ^company, company_ids: [^company]}] = tasks()

    # The same minute read again starts nothing more.
    Crm.Repo.update_all("workflow_cursors",
      set: [position: DateTime.add(DateTime.utc_now(), -60)]
    )

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert [_one] = runs(w)
  end

  test "a hidden thread link still triggers its workflow exactly once" do
    {workflow, _} =
      workflow(%{kind: :record_event, event: "thread.linked"}, [
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Call"})}
      ])

    set_cursor("events", 60)
    cmd("crm.link_thread", %{message_thread_id: "unresolved", opportunity_id: "deal"})
    EhosContract.Testing.drain()

    assert {:ok, []} = ContractCall.query(@tim, "crm.timeline", %{record_id: "deal"})

    for _ <- 1..2 do
      perform_job(Crm.Workflows.Triggers, %{})
      run_jobs()
      assert [%{status: :completed}] = runs(workflow)
      assert [%{title: "Call"}] = tasks()
    end
  end

  test "an event the timeline writes late, after the trigger read past its time, still starts a run" do
    {w, _v} =
      workflow(%{kind: :record_event, event: "company.added"}, [
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Call"})}
      ])

    perform_job(Crm.Workflows.Triggers, %{})
    %{company_id: company} = cmd("crm.add_company", %{name: "Airbnb"})
    EhosContract.Testing.drain()

    # It happened before the trigger last read, and was written to the timeline only now.
    Crm.Repo.update_all(
      from(a in "timeline_activities", where: a.record_id == ^company),
      set: [happened_at: DateTime.add(DateTime.utc_now(), -120)]
    )

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert [%{status: :completed}] = runs(w)
  end

  test "the timeline written before the trigger could tell when starts nothing" do
    perform_job(Crm.Workflows.Triggers, %{})
    %{company_id: company} = cmd("crm.add_company", %{name: "Airbnb"})
    EhosContract.Testing.drain()

    # As the rows the timeline had before its rows said when they were written.
    Crm.Repo.update_all(from(a in "timeline_activities", where: a.record_id == ^company),
      set: [written_at: nil]
    )

    {w, _v} =
      workflow(%{kind: :record_event, event: "company.added"}, [
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Call"})}
      ])

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert [] = runs(w)
  end

  defp company_added_workflow do
    {w, _v} =
      workflow(%{kind: :record_event, event: "company.added"}, [
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Call"})}
      ])

    w
  end

  defp set_activity(record, fields),
    do:
      Crm.Repo.update_all(from(a in "timeline_activities", where: a.record_id == ^record),
        set: fields
      )

  defp set_cursor(name, seconds_ago) do
    Crm.Repo.insert_all(
      "workflow_cursors",
      [%{name: name, position: DateTime.add(DateTime.utc_now(), -seconds_ago)}],
      on_conflict: {:replace, [:position]},
      conflict_target: :name
    )
  end

  test "events written while the trigger did not run start their runs once it runs again" do
    w = company_added_workflow()
    set_cursor("events", 3600)
    set_cursor("events_read", 30 * 60)

    %{company_id: company} = cmd("crm.add_company", %{name: "Airbnb"})
    EhosContract.Testing.drain()
    ago = DateTime.add(DateTime.utc_now(), -20 * 60)
    set_activity(company, happened_at: ago, written_at: ago)

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert [%{status: :completed}] = runs(w)
  end

  test "a timeline written again, its events long past, starts nothing" do
    w = company_added_workflow()
    set_cursor("events", 3600)
    set_cursor("events_read", 60)

    %{company_id: company} = cmd("crm.add_company", %{name: "Airbnb"})
    EhosContract.Testing.drain()
    set_activity(company, happened_at: DateTime.add(DateTime.utc_now(), -3 * 86_400))

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert [] = runs(w)
  end

  test "a schedule missed while the trigger ran late fires once, not once a minute missed" do
    {w, _v} = workflow(%{kind: :cron, cron: "* * * * *"}, [])

    minute = DateTime.utc_now() |> DateTime.truncate(:second) |> Map.put(:second, 0)

    Crm.Repo.insert_all("workflow_cursors", [
      %{name: "cron", position: DateTime.add(minute, -3 * 60)}
    ])

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert length(runs(w)) == 1

    perform_job(Crm.Workflows.Triggers, %{})
    run_jobs()
    assert length(runs(w)) == 1
  end

  test "what a run found is not kept once it ends" do
    cmd("crm.add_person", %{
      name: %{first_name: "Brian"},
      emails: %{primary_email: "b@airbnb.com"}
    })

    {w, _v} =
      workflow(%{kind: :manual}, [
        %{kind: :find_records, capability: "crm.list_people", input: "{}"}
      ])

    cmd("crm.trigger_workflow", %{workflow_id: w})
    run_jobs()
    assert [%{status: :completed}] = runs(w)

    assert Crm.Repo.all(from(c in "workflow_run_contexts", select: c.context)) == [%{}]
  end

  @tag timeout: 5_000
  test "a test that does not hold skips no step backwards" do
    {w, _v} =
      workflow(%{kind: :manual}, [
        %{kind: :if_else, condition: "1 > 2", skip: -1},
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Next"})}
      ])

    cmd("crm.trigger_workflow", %{workflow_id: w})
    run_jobs()
    assert [%{status: :completed}] = runs(w)
    assert [%{title: "Next"}] = tasks()
  end

  test "a step that crashes fails the run, and is not run again" do
    {w, _v} =
      workflow(%{kind: :manual}, [
        %{kind: :send_email, to: "brian@airbnb.com", subject: "Hi", text: "Hello"}
      ])

    Crm.Campaigns.TestMailer.answer(fn _message ->
      raise "the relay's answer could not be read"
    end)

    cmd("crm.trigger_workflow", %{workflow_id: w})
    run_jobs()

    assert [%{status: :failed, failure: "step 0: crashed"}] = runs(w)
    assert_received {:delivered, _message}
    refute_received {:delivered, _message}
  end

  test "a run whose job was cut off is ended, not run again" do
    {w, _v} =
      workflow(%{kind: :manual}, [
        %{kind: :send_email, to: "brian@airbnb.com", subject: "Hi", text: "Hello"}
      ])

    cmd("crm.trigger_workflow", %{workflow_id: w})
    EhosContract.Testing.drain()
    [job] = all_enqueued(worker: Crm.Workflows.Runner)

    # Tried again, as Oban's lifeline tries a job its node was killed under.
    assert :ok = perform_job(Crm.Workflows.Runner, job.args, attempt: 2)
    refute_received {:delivered, _message}
    assert [%{status: :failed, failure: "step 0: interrupted"}] = runs(w)
  end

  test "a step a rule refuses fails the run with the rule's name" do
    cmd("crm.add_company", %{name: "Airbnb", domain_name: %{primary_link_url: "airbnb.com"}})

    {w, _v} =
      workflow(%{kind: :manual}, [
        %{
          kind: :create_record,
          capability: "crm.add_company",
          input: ~s({"name": "Again", "domain_name": {"primary_link_url": "airbnb.com"}})
        }
      ])

    cmd("crm.trigger_workflow", %{workflow_id: w})
    run_jobs()

    assert [%{status: :failed, failure: "step 0: one_company_per_domain"}] = runs(w)
  end

  test "a delay resumes, a test skips, and a search feeds what follows" do
    {w, _v} =
      workflow(%{kind: :manual}, [
        %{kind: :find_records, capability: "crm.list_tasks", input: "{}"},
        %{kind: :if_else, condition: "{{steps.0.count}} > 5", skip: 1},
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Never"})},
        %{kind: :delay, minutes: 10},
        %{
          kind: :create_record,
          capability: "crm.create_task",
          input: ~s({"title": "After {{steps.0.count}} tasks"})
        }
      ])

    cmd("crm.trigger_workflow", %{workflow_id: w})
    EhosContract.Testing.drain()
    Oban.drain_queue(queue: :workflows)
    assert [%{status: :running}] = runs(w)
    assert [] = tasks()

    Oban.drain_queue(queue: :workflows, with_scheduled: true)
    assert [%{status: :completed}] = runs(w)
    assert [%{title: "After 0 tasks"}] = tasks()
  end

  test "a delay as the first step resumes, and so does a wait that checks again" do
    {w, _v} =
      workflow(%{kind: :manual}, [
        %{kind: :delay, minutes: 1},
        %{kind: :create_record, capability: "crm.create_task", input: ~s({"title": "Later"})}
      ])

    cmd("crm.trigger_workflow", %{workflow_id: w})
    EhosContract.Testing.drain()
    Oban.drain_queue(queue: :workflows)
    assert [%{status: :running}] = runs(w)

    Oban.drain_queue(queue: :workflows, with_scheduled: true)
    assert [%{status: :completed}] = runs(w)
    assert [%{title: "Later"}] = tasks()
  end

  test "a run started again once it ended does nothing again" do
    {w, v} =
      workflow(%{kind: :manual}, [
        %{kind: :send_email, to: "brian@airbnb.com", subject: "Hi", text: "Hello"}
      ])

    run = %{run_id: "run-1", workflow_id: w, version_id: v, trigger: :manual}
    Crm.Workflows.Runner.start(run)
    run_jobs()
    assert_received {:delivered, _message}
    assert [%{status: :completed}] = runs(w)

    # The effect that starts a triggered run is delivered at least once.
    Crm.Workflows.Runner.start(run)
    run_jobs()
    refute_received {:delivered, _message}
  end

  test "a workflow without an active version is not triggered; activating another puts one aside" do
    %{workflow_id: w} = cmd("crm.create_workflow", %{name: "Follow up"})

    assert {:error, "A workflow runs only with an active version"} =
             ContractCall.command(@tim, "crm.trigger_workflow", %{workflow_id: w})

    %{version_id: v1} =
      cmd("crm.draft_version", %{workflow_id: w, trigger: %{kind: :manual}, steps: []})

    cmd("crm.activate_workflow", %{version_id: v1})

    %{version_id: v2} =
      cmd("crm.draft_version", %{workflow_id: w, trigger: %{kind: :manual}, steps: []})

    cmd("crm.activate_workflow", %{version_id: v2})

    statuses =
      Map.new(
        ContractCall.rows(@tim, "crm.versions_of_workflow", %{workflow_id: w}),
        &{&1.version_id, &1.status}
      )

    assert statuses == %{v1 => "deactivated", v2 => "active"}

    assert {:error,
            "Only a draft is activated, or, once put aside, the last version that was active"} =
             ContractCall.command(@tim, "crm.activate_workflow", %{version_id: v1})
  end

  test "a webhook with a credential triggers the workflow with its body", %{conn: conn} do
    {w, _v} =
      workflow(%{kind: :webhook}, [
        %{
          kind: :create_record,
          capability: "crm.create_task",
          input: ~s({"title": "Order {{trigger.payload.order}}"})
        }
      ])

    token = credential("app-shop", ["crm.trigger_workflow"])

    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/hooks/workflows/#{w}", %{order: "42"})

    assert %{"triggered" => ^w} = json_response(conn, 202)

    run_jobs()
    assert [%{title: "Order 42"}] = tasks()

    refused =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> credential("app-shop", []))
      |> post("/hooks/workflows/#{w}", %{})

    assert refused.status in [403, 422]
    assert build_conn() |> post("/hooks/workflows/#{w}", %{}) |> Map.fetch!(:status) == 401
  end
end
