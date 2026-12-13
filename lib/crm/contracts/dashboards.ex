defmodule Crm.Contracts.Dashboards do
  @moduledoc """
  The dashboards members build: Twenty's Dashboard and its widgets. A dashboard is a title and a
  layout, an ordered list of widgets, each a chart over one of the CRM's lists (companies,
  people, opportunities, notes, tasks), grouped by one of its fields. Every member sees every
  dashboard, and what a widget shows is read as whoever looks at it, so it shows them nothing
  their roles do not grant. A dashboard is changed whole, deleted to the trash, restored, and
  destroyed for good, by a member or 30 days after it was deleted.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :activities, id: "crm.dashboards"

  aggregate :dashboard, "Dashboard" do
    identity(:dashboard_id, generated: :uuid)

    lifecycle do
      status(:active, "Active")
      status(:deleted, "In the trash")
      status(:destroyed, "Destroyed for good", final: true)
      initial(:active, on: :created)
      transition(:active, :deleted, :deleted)
      transition(:deleted, :restored, :active)
      transition(:deleted, :destroyed, :destroyed)
    end

    state do
      field(:deletion_event_id, :id, optional: true)
      field(:deleted_at, :timestamp, optional: true)
    end

    invariant(
      :current_trash_period,
      "Automatic destruction requires the current deletion event and 30 full days in the trash"
    )

    invariant(:only_an_active_dashboard, "A dashboard in the trash is not changed")
    invariant(:only_a_deleted_dashboard, "Only a dashboard in the trash is restored or destroyed")

    command :create_dashboard, "Create a dashboard",
      by: :member,
      creates: true,
      emits: :created,
      rejects: :known_lists do
      field(:title, :string, optional: true)
      field(:layout, :layout, optional: true, label: "No widget, unless given")

      constraint(
        :known_lists,
        "A widget reads one of the CRM's lists, with parameters that list takes, grouped by a field it has"
      )
    end

    command :edit_dashboard, "Change a dashboard: its title and its widgets",
      by: :member,
      emits: :edited,
      rejects: [:only_an_active_dashboard, :known_lists],
      from: :active,
      or_rejects: :only_an_active_dashboard do
      field(:title, :string, optional: true)
      field(:layout, :layout)

      constraint(
        :known_lists,
        "A widget reads one of the CRM's lists, with parameters that list takes, grouped by a field it has"
      )
    end

    command(:delete_dashboard, "Delete a dashboard to the trash",
      by: :member,
      emits: :deleted,
      rejects: :only_an_active_dashboard,
      from: :active,
      or_rejects: :only_an_active_dashboard
    )

    command(:restore_dashboard, "Restore a dashboard from the trash",
      by: :member,
      emits: :restored,
      rejects: :only_a_deleted_dashboard,
      from: :deleted,
      or_rejects: :only_a_deleted_dashboard
    )

    command :destroy_dashboard, "Destroy a dashboard in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_dashboard, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_dashboard do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :created, "Dashboard created" do
      field(:title, :string, optional: true)
      field(:layout, :layout)
    end

    event :edited, "Dashboard changed" do
      field(:title, :string, optional: true)
      field(:layout, :layout)
    end

    event(:deleted, "Dashboard deleted to the trash")
    event(:restored, "Dashboard restored from the trash")
    event(:destroyed, "Dashboard destroyed for good")
  end

  read_model :dashboards, "Dashboards",
    projects: [:created, :edited, :deleted, :restored, :destroyed] do
    field(:dashboard_id, {:id, :dashboard})
    field(:title, :string, optional: true)
    field(:layout, :layout)
    field(:created_by, {:id, :workspace_member}, optional: true)
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  query :list_dashboards, "Dashboards, by title", reads: :dashboards, by: :member do
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  query :find_dashboard, "A dashboard", reads: :dashboards, by: :member, returns: :one do
    param(:dashboard_id, {:id, :dashboard})
  end

  process_manager :empty_trash, "A dashboard's time in the trash" do
    correlate(:dashboard_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)

    timer(:purge, "The end of its time in the trash",
      wait: {30, :day},
      issues: :destroy_dashboard
    )

    ends_on(:destroyed)
  end

  scenario "a member creates a dashboard of open opportunities by stage" do
    command(:create_dashboard, %{
      title: "Pipeline",
      layout: %{
        widgets: [
          %{
            title: "By stage",
            kind: :bar,
            query: "crm.list_opportunities",
            group_by: "stage"
          }
        ]
      }
    })

    expect(:created, %{title: "Pipeline"})
  end

  scenario "a member creates an empty dashboard" do
    command(:create_dashboard, %{title: "Mine"})
    expect(:created, %{title: "Mine", layout: %{widgets: []}})
  end

  scenario "a widget does not read what is not one of the CRM's lists" do
    command(:create_dashboard, %{
      title: "Pipeline",
      layout: %{widgets: [%{title: "Keys", kind: :table, query: "crm.blocklist_of_member"}]}
    })

    rejected(:known_lists)
  end

  scenario "a widget does not group by a field its list does not have" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})

    command(:edit_dashboard, %{
      layout: %{
        widgets: [
          %{title: "By x", kind: :bar, query: "crm.list_companies", group_by: "stage"}
        ]
      }
    })

    rejected(:known_lists)
  end

  scenario "a widget does not pass a list a parameter it does not take" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})

    command(:edit_dashboard, %{
      layout: %{
        widgets: [
          %{
            title: "Won",
            kind: :number,
            query: "crm.list_opportunities",
            parameters: ~s({"owner": "member-tim"})
          }
        ]
      }
    })

    rejected(:known_lists)
  end

  scenario "a member changes a dashboard" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})

    command(:edit_dashboard, %{
      title: "Won deals",
      layout: %{
        widgets: [
          %{
            title: "Won",
            kind: :number,
            query: "crm.list_opportunities",
            parameters: ~s({"stage": "customer"})
          }
        ]
      }
    })

    expect(:edited, %{title: "Won deals"})
  end

  scenario "a dashboard in the trash is not changed" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    given(:deleted)
    command(:edit_dashboard, %{layout: %{widgets: []}})
    rejected(:only_an_active_dashboard)
  end

  scenario "a member deletes a dashboard to the trash" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    command(:delete_dashboard)
    expect(:deleted)
  end

  scenario "a member restores a dashboard from the trash" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    given(:deleted)
    command(:restore_dashboard)
    expect(:restored)
  end

  scenario "an active dashboard is not restored" do
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    command(:restore_dashboard)
    rejected(:only_a_deleted_dashboard)
  end

  scenario "a member destroys a dashboard in the trash for good" do
    actor(:member)
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    given(:deleted)
    command(:destroy_dashboard)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy a dashboard deleted again" do
    actor(:member)
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_dashboard)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy a dashboard deleted again" do
    actor(:member)
    given(:created, %{title: "Pipeline", layout: %{widgets: []}})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_dashboard, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "a dashboard left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{dashboard_id: "dashboard-1"})
    on(:purge)
    issues(:destroy_dashboard, %{dashboard_id: "dashboard-1"})
  end

  scenario "a dashboard deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{dashboard_id: "dashboard-1"})
    sets(:purge)
  end

  scenario "a dashboard restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{dashboard_id: "dashboard-1"})
    on(:restored, %{dashboard_id: "dashboard-1"})
    cancels(:purge)
  end

  scenario "a dashboard deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{dashboard_id: "dashboard-1"})
    given(:restored, %{dashboard_id: "dashboard-1"})
    on(:deleted, %{dashboard_id: "dashboard-1"})
    sets(:purge)
  end

  scenario "a dashboard destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{dashboard_id: "dashboard-1"})
    on(:destroyed, %{dashboard_id: "dashboard-1"})
    ended(true)
  end

  scenario "the active dashboards, by title" do
    given(:created, %{dashboard_id: "dashboard-b", title: "Pipeline", layout: %{widgets: []}})
    given(:created, %{dashboard_id: "dashboard-a", title: "Activity", layout: %{widgets: []}})
    given(:created, %{dashboard_id: "dashboard-c", title: "Old", layout: %{widgets: []}})
    given(:deleted, %{dashboard_id: "dashboard-c"})
    query(:list_dashboards)
    answers([%{title: "Activity"}, %{title: "Pipeline"}])
  end

  scenario "one dashboard" do
    given(:created, %{dashboard_id: "dashboard-a", title: "Pipeline", layout: %{widgets: []}})
    query(:find_dashboard, %{dashboard_id: "dashboard-a"})
    answers(%{title: "Pipeline"})
  end
end
