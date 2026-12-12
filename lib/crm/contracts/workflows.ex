defmodule Crm.Contracts.Workflows do
  @moduledoc """
  Workflows members build: Twenty's Workflow, WorkflowVersion and WorkflowRun. A workflow has
  versions, each a trigger and an ordered list of steps; a draft is written and changed, then
  activated, and activating one puts the workflow's previous active version aside. Only a draft
  is activated, or, once put aside, the last version that was. A member triggers an active
  workflow by hand, or an application with a credential through its webhook; a record's event
  and a schedule trigger it by themselves.

  A run is the workflow's own (`:workflow`): it records that it started, each step it completed,
  and that it completed or failed, with the rule that refused it. Its steps issue only the
  commands and ask only the queries whose `by:` names `:workflow`.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :automation, id: "crm.workflows"

  aggregate :workflow, "Workflow" do
    identity(:workflow_id, generated: :uuid)

    invariant(:only_an_active_workflow, "A workflow runs only with an active version")

    command :create_workflow, "Create a workflow", by: :member, creates: true, emits: :created do
      field(:name, :string)
    end

    command :rename_workflow, "Rename a workflow", by: :member, emits: :renamed do
      field(:name, :string)
    end

    command :trigger_workflow, "Run a workflow now, by hand or through its webhook",
      by: :member,
      emits: :triggered,
      rejects: :only_an_active_workflow do
      field(:record_id, :id, optional: true, label: "The record it runs for")
      field(:payload, :string, optional: true, label: "What a webhook sent, as JSON")
      field(:version_id, {:id, :version}, supplied_by: :host, optional: true)
    end

    event :created, "Workflow created" do
      field(:name, :string)
    end

    event :renamed, "Workflow renamed" do
      field(:name, :string)
    end

    event :triggered, "Workflow triggered" do
      field(:version_id, {:id, :version})
      field(:record_id, :id, optional: true)
      field(:payload, :string, optional: true)
    end
  end

  aggregate :version, "Version" do
    identity(:version_id, generated: :uuid)

    lifecycle do
      status(:draft, "Draft")
      status(:active, "Active")
      status(:deactivated, "Put aside")
      status(:archived, "Archived", final: true)
      initial(:draft, on: :drafted)
      transition([:draft, :deactivated], :activated, :active)
      transition(:active, :deactivated, :deactivated)
      transition([:draft, :deactivated], :archived, :archived)
    end

    state do
      field(:never_active, :boolean, default: true)
    end

    invariant(:only_a_draft, "Only a draft is changed")

    invariant(
      :activation_rule,
      "Only a draft is activated, or, once put aside, the last version that was active"
    )

    invariant(:only_an_active_version, "Only an active version is put aside")
    invariant(:not_active, "An active version is not archived")

    command :draft_version, "Write a version of a workflow",
      by: :member,
      creates: true,
      emits: :drafted,
      rejects: :known_steps do
      field(:workflow_id, {:id, :workflow})
      field(:trigger, :workflow_trigger)
      field(:steps, {:list, :workflow_step})
      constraint(:known_steps, "Each step calls a command or a query a workflow may")
    end

    command :edit_version, "Change a draft version",
      by: :member,
      emits: :edited,
      rejects: [:only_a_draft, :known_steps],
      from: :draft,
      or_rejects: :only_a_draft do
      field(:trigger, :workflow_trigger)
      field(:steps, {:list, :workflow_step})
      constraint(:known_steps, "Each step calls a command or a query a workflow may")
    end

    command :activate_workflow, "Activate a version of a workflow",
      by: :member,
      emits: :activated,
      rejects: :activation_rule,
      from: [:draft, :deactivated],
      or_rejects: :activation_rule do
      field(:last_active, :boolean,
        supplied_by: :host,
        label: "Whether it is the workflow's version last active"
      )

      field(:previous_version_id, {:id, :version}, supplied_by: :host, optional: true)
    end

    command(:deactivate_workflow, "Put an active version aside",
      by: :member,
      emits: :deactivated,
      rejects: :only_an_active_version,
      from: :active,
      or_rejects: :only_an_active_version
    )

    command(:archive_version, "Archive a version",
      by: :member,
      emits: :archived,
      rejects: :not_active,
      from: [:draft, :deactivated],
      or_rejects: :not_active
    )

    event :drafted, "Version written" do
      field(:workflow_id, {:id, :workflow})
      field(:trigger, :workflow_trigger)
      field(:steps, {:list, :workflow_step})
    end

    event :edited, "Version changed" do
      field(:trigger, :workflow_trigger)
      field(:steps, {:list, :workflow_step})
    end

    event :activated, "Version activated" do
      field(:previous_version_id, {:id, :version}, optional: true)
    end

    event(:deactivated, "Version put aside")
    event(:archived, "Version archived")
  end

  aggregate :run, "Run" do
    identity(:run_id)

    lifecycle do
      status(:running, "Running")
      status(:completed, "Completed", final: true)
      status(:failed, "Failed", final: true)
      initial(:running, on: :started)
      transition(:running, :completed, :completed)
      transition(:running, :halted, :failed)
    end

    event :started, "Run started", recorded_by: :workflow do
      field(:workflow_id, {:id, :workflow})
      field(:version_id, {:id, :version})
      field(:trigger, :trigger_kind)
      field(:record_id, :id, optional: true)
    end

    event :step_completed, "Step completed", recorded_by: :workflow do
      field(:index, :integer)
      field(:kind, :step_kind)
      field(:outcome, :string, optional: true, label: "What it did: ran, skipped, found 3")
    end

    event(:completed, "Run completed", recorded_by: :workflow)

    event :halted, "Run halted on a step", recorded_by: :workflow do
      field(:index, :integer)
      field(:reason, :string, label: "The rule that refused its step, or why it could not run")
    end
  end

  policy(:put_previous_aside, "Activating a version puts the previous active one aside",
    handles: :activated,
    issues: :deactivate_workflow
  )

  effect(:start_triggered_run, "Start a run of a triggered workflow",
    handles: :triggered,
    idempotency: [key: :event_id, owner: :self]
  )

  read_model :workflows, "Workflows",
    projects: [:created, :renamed, :drafted, :activated, :deactivated] do
    field(:workflow_id, {:id, :workflow})
    field(:name, :string)
    field(:active_version_id, {:id, :version}, optional: true)
    field(:last_active_version_id, {:id, :version}, optional: true)
    field(:version_ids, {:list, :id})
    field(:added_at, :timestamp)
  end

  read_model :versions, "Versions",
    projects: [:drafted, :edited, :activated, :deactivated, :archived] do
    field(:version_id, {:id, :version})
    field(:workflow_id, {:id, :workflow})
    field(:trigger, :workflow_trigger)
    field(:steps, {:list, :workflow_step})
    field(:status, :string, label: "draft, active, deactivated or archived")
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
  end

  read_model :runs, "Runs", projects: [:started, :step_completed, :completed, :halted] do
    field(:run_id, {:id, :run})
    field(:workflow_id, {:id, :workflow})
    field(:version_id, {:id, :version})
    field(:trigger, :trigger_kind)
    field(:record_id, :id, optional: true)
    field(:status, :run_status)
    field(:steps, {:list, :string}, label: "Each step completed: its index, kind and outcome")
    field(:failure, :string, optional: true)
    field(:started_at, :timestamp)
    field(:ended_at, :timestamp, optional: true)
  end

  query(:list_workflows, "Workflows, by name", reads: :workflows, by: :member)

  query :find_workflow, "A workflow", reads: :workflows, by: :member, returns: :one do
    param(:workflow_id, {:id, :workflow})
  end

  query :versions_of_workflow, "A workflow's versions, newest first",
    reads: :versions,
    by: :member do
    param(:workflow_id, {:id, :workflow})
  end

  query :runs_of_workflow, "A workflow's runs, newest first", reads: :runs, by: :member do
    param(:workflow_id, {:id, :workflow})
  end

  @steps [
    %{
      kind: :create_record,
      capability: "crm.create_task",
      input: ~s({"title": "Call {{trigger.record_id}}"})
    }
  ]

  scenario "a member creates a workflow" do
    command(:create_workflow, %{name: "Follow up new companies"})
    expect(:created, %{name: "Follow up new companies"})
  end

  scenario "a member renames a workflow" do
    given(:created, %{name: "Follow up"})
    command(:rename_workflow, %{name: "Follow up new companies"})
    expect(:renamed)
  end

  scenario "a member triggers an active workflow" do
    given(:created, %{name: "Follow up"})
    command(:trigger_workflow, %{record_id: "company-1", version_id: "version-1"})
    expect(:triggered, %{version_id: "version-1"})
  end

  scenario "a workflow without an active version is not triggered" do
    given(:created, %{name: "Follow up"})
    command(:trigger_workflow, %{record_id: "company-1"})
    rejected(:only_an_active_workflow)
  end

  scenario "a member writes a version" do
    command(:draft_version, %{
      workflow_id: "workflow-1",
      trigger: %{kind: :record_event, event: "company.added"},
      steps: @steps
    })

    expect(:drafted, %{workflow_id: "workflow-1"})
  end

  scenario "a step does not call what a workflow may not" do
    command(:draft_version, %{
      workflow_id: "workflow-1",
      trigger: %{kind: :manual},
      steps: [%{kind: :create_record, capability: "crm.connect_account"}]
    })

    rejected(:known_steps)
  end

  scenario "a member changes a draft" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    command(:edit_version, %{trigger: %{kind: :manual}, steps: @steps})
    expect(:edited)
  end

  scenario "a draft's step does not ask what a workflow may not" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})

    command(:edit_version, %{
      trigger: %{kind: :manual},
      steps: [%{kind: :find_records, capability: "crm.blocklist_of_member"}]
    })

    rejected(:known_steps)
  end

  scenario "an active version is not changed" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    given(:activated)
    command(:edit_version, %{trigger: %{kind: :manual}, steps: []})
    rejected(:only_a_draft)
  end

  scenario "a member activates a draft" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    command(:activate_workflow, %{last_active: false, previous_version_id: "version-0"})
    expect(:activated, %{previous_version_id: "version-0"})
  end

  scenario "the version last active is activated again" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    given(:activated)
    given(:deactivated)
    command(:activate_workflow, %{last_active: true})
    expect(:activated)
  end

  scenario "an older version put aside is not activated again" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    given(:activated)
    given(:deactivated)
    command(:activate_workflow, %{last_active: false})
    rejected(:activation_rule)
  end

  scenario "a member puts an active version aside" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    given(:activated)
    command(:deactivate_workflow)
    expect(:deactivated)
  end

  scenario "a draft is not put aside" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    command(:deactivate_workflow)
    rejected(:only_an_active_version)
  end

  scenario "a member archives a draft" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    command(:archive_version)
    expect(:archived)
  end

  scenario "a member archives a version put aside" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    given(:activated)
    given(:deactivated)
    command(:archive_version)
    expect(:archived)
  end

  scenario "an active version is not archived" do
    given(:drafted, %{workflow_id: "workflow-1", trigger: %{kind: :manual}, steps: []})
    given(:activated)
    command(:archive_version)
    rejected(:not_active)
  end

  scenario "activating a version puts the previous one aside" do
    target(:put_previous_aside)
    on(:activated, %{version_id: "version-2", previous_version_id: "version-1"})
    issues(:deactivate_workflow, %{version_id: "version-1"})
  end

  scenario "a run starts" do
    actor(:workflow)

    record(:started, %{
      run_id: "run-1",
      workflow_id: "workflow-1",
      version_id: "version-1",
      trigger: :manual
    })

    expect(:started)
  end

  scenario "a run completes a step" do
    actor(:workflow)

    given(:started, %{
      run_id: "run-1",
      workflow_id: "w-1",
      version_id: "v-1",
      trigger: :manual
    })

    record(:step_completed, %{index: 0, kind: :create_record, outcome: "ran"})
    expect(:step_completed)
  end

  scenario "a run completes" do
    actor(:workflow)

    given(:started, %{
      run_id: "run-1",
      workflow_id: "w-1",
      version_id: "v-1",
      trigger: :manual
    })

    record(:completed)
    expect(:completed)
  end

  scenario "a run fails on a step's refusal" do
    actor(:workflow)

    given(:started, %{
      run_id: "run-1",
      workflow_id: "w-1",
      version_id: "v-1",
      trigger: :manual
    })

    record(:halted, %{index: 0, reason: "one_company_per_domain"})
    expect(:halted)
  end

  scenario "the workflows, by name, with their active version" do
    given(:created, %{workflow_id: "workflow-b", name: "Renewals"})
    given(:created, %{workflow_id: "workflow-a", name: "Follow up"})
    query(:list_workflows)
    answers([%{name: "Follow up"}, %{name: "Renewals"}])
  end

  scenario "one workflow" do
    given(:created, %{workflow_id: "workflow-a", name: "Follow up"})
    query(:find_workflow, %{workflow_id: "workflow-a"})
    answers(%{name: "Follow up"})
  end

  scenario "a workflow's versions" do
    given(:drafted, %{version_id: "v-1", workflow_id: "w-1", trigger: %{kind: :manual}, steps: []})

    given(:drafted, %{version_id: "v-2", workflow_id: "w-2", trigger: %{kind: :manual}, steps: []})

    query(:versions_of_workflow, %{workflow_id: "w-1"})
    answers([%{version_id: "v-1", status: "draft"}])
  end

  scenario "a workflow's runs, with their steps" do
    given(:started, %{run_id: "r-1", workflow_id: "w-1", version_id: "v-1", trigger: :manual})
    given(:step_completed, %{run_id: "r-1", index: 0, kind: :create_record, outcome: "ran"})
    given(:completed, %{run_id: "r-1"})
    query(:runs_of_workflow, %{workflow_id: "w-1"})
    answers([%{run_id: "r-1", status: :completed, steps: ["0 create_record: ran"]}])
  end
end
