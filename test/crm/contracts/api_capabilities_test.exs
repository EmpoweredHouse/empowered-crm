defmodule Crm.Contracts.ApiCapabilitiesTest do
  use CrmWeb.ApiCase

  defp entry(capability, :command, params),
    do: {capability, &command(&1, capability, params, Ecto.UUID.generate())}

  defp entry(capability, :query, params), do: {capability, &query(&1, capability, params)}

  test "every command and query refuses a credential without its capability" do
    link = %{company_id: "company-1"}

    entries =
      Map.new([
        entry("crm.revise_opportunity_view", :command, %{}),
        entry("crm.save_opportunity_view", :command, %{}),
        entry("crm.list_opportunity_views", :query, %{page: "1", page_size: "20"}),
        entry("crm.resolve_opportunity_view", :query, %{
          opportunity_view_id: "11111111-1111-4111-8111-111111111111"
        }),
        entry("crm.clear_company_employee_count", :command, %{}),
        entry("crm.clear_company_icp", :command, %{}),
        entry("crm.clear_company_industry", :command, %{}),
        entry("crm.set_company_employee_count", :command, %{}),
        entry("crm.set_company_icp", :command, %{}),
        entry("crm.set_company_industry", :command, %{}),
        entry("crm.list_company_qualifications", :query, %{record_ids: "company-1"}),
        entry("crm.confirm_booking", :command, %{}),
        entry("crm.correct_booking", :command, %{}),
        entry("crm.set_booking_day_benchmark", :command, %{}),
        entry("crm.withdraw_booking", :command, %{}),
        entry("crm.find_booking", :query, %{booking_id: "booking-1"}),
        entry("crm.find_booking_day_benchmark", :query, %{benchmark_id: "2026"}),
        entry("crm.find_company_abv", :query, %{company_id: "company-1", surface: "detail"}),
        entry("crm.explain_company_abv", :query, %{company_id: "company-1", surface: "detail"}),
        entry("crm.explain_company_metric", :query, %{
          company_id: "company-1",
          metric_id: "268da95d-6536-47de-b596-989a9a59154f",
          surface: "detail"
        }),
        entry("crm.explain_opportunity_metric", :query, %{
          opportunity_id: "opportunity-1",
          metric_id: "268da95d-6536-47de-b596-989a9a59154f",
          surface: "detail"
        }),
        entry("crm.company_abv_totals", :query, %{}),
        entry("crm.activate_metric_formula", :command, %{}),
        entry("crm.save_metric_formula", :command, %{}),
        entry("crm.find_metric_formula", :query, %{
          metric_id: "268da95d-6536-47de-b596-989a9a59154f",
          version: "1"
        }),
        entry("crm.add_industry", :command, %{}),
        entry("crm.archive_industry", :command, %{}),
        entry("crm.move_industry", :command, %{}),
        entry("crm.rename_industry", :command, %{}),
        entry("crm.restore_industry", :command, %{}),
        entry("crm.get_industry_tree", :query, %{}),
        entry("crm.set_reporting_currency", :command, %{}),
        entry("crm.find_reporting_currency", :query, %{}),
        entry("crm.clear_company_custom_value", :command, %{}),
        entry("crm.clear_opportunity_custom_value", :command, %{}),
        entry("crm.clear_person_custom_value", :command, %{}),
        entry("crm.set_company_custom_value", :command, %{}),
        entry("crm.set_opportunity_custom_value", :command, %{}),
        entry("crm.set_person_custom_value", :command, %{}),
        entry("crm.company_custom_value_history", :query, %{
          company_id: "company-1",
          cursor: "start",
          field_id: "field-1",
          limit: "20"
        }),
        entry("crm.list_company_custom_values", :query, %{
          field_id: "field-1",
          record_ids: "company-1"
        }),
        entry("crm.list_opportunity_custom_values", :query, %{
          field_id: "field-1",
          record_ids: "opportunity-1"
        }),
        entry("crm.list_person_custom_values", :query, %{
          field_id: "field-1",
          record_ids: "person-1"
        }),
        entry("crm.opportunity_custom_value_history", :query, %{
          cursor: "start",
          field_id: "field-1",
          limit: "20",
          opportunity_id: "opportunity-1"
        }),
        entry("crm.person_custom_value_history", :query, %{
          cursor: "start",
          field_id: "field-1",
          limit: "20",
          person_id: "person-1"
        }),
        entry("crm.activate_manual_metric", :command, %{}),
        entry("crm.define_metric", :command, %{}),
        entry("crm.restore_metric_version", :command, %{}),
        entry("crm.revise_metric", :command, %{}),
        entry("crm.set_metric_enabled", :command, %{}),
        entry("crm.find_metric", :query, %{metric_id: "metric-1"}),
        entry("crm.list_metrics", :query, %{page: "1", page_size: "25", record_kind: "company"}),
        entry("crm.metric_dependencies", :query, %{metric_id: "metric-1"}),
        entry("crm.archive_custom_field", :command, %{}),
        entry("crm.define_custom_field", :command, %{}),
        entry("crm.revise_custom_field", :command, %{}),
        entry("crm.custom_field_dependencies", :query, %{field_id: "field-1"}),
        entry("crm.find_custom_field", :query, %{field_id: "field-1"}),
        entry("crm.list_custom_fields", :query, %{
          cursor: "start",
          limit: "25",
          record_kind: "company",
          status: "active"
        }),
        entry("crm.clear_account_rating", :command, %{}),
        entry("crm.set_account_brief", :command, %{}),
        entry("crm.set_account_rating", :command, %{}),
        entry("crm.set_account_tags", :command, %{}),
        entry("crm.find_account_context", :query, %{company_id: "company-1"}),
        entry("crm.publish_workspace_view", :command, %{}),
        entry("crm.revise_workspace_view", :command, %{}),
        entry("crm.withdraw_workspace_view", :command, %{}),
        entry("crm.find_workspace_view", :query, %{workspace_view_id: "view-1"}),
        entry("crm.list_workspace_views", :query, %{kind: "company", page: "1", page_size: "25"}),
        entry("crm.claim_person_ownership", :command, %{}),
        entry("crm.release_person_ownership", :command, %{}),
        entry("crm.find_person_ownership", :query, %{person_id: "person-1"}),
        entry("crm.clear_main_contact", :command, %{}),
        entry("crm.select_main_contact", :command, %{}),
        entry("crm.find_company_main_contact", :query, %{company_id: "company-1"}),
        entry("crm.add_company", :command, %{name: "Airbnb"}),
        entry("crm.edit_company", :command, %{company_id: "company-1", name: "Airbnb"}),
        entry("crm.assign_account_owner", :command, %{company_id: "company-1"}),
        entry("crm.delete_company", :command, %{company_id: "company-1"}),
        entry("crm.restore_company", :command, %{company_id: "company-1"}),
        entry("crm.destroy_company", :command, %{company_id: "company-1"}),
        entry("crm.list_companies", :query, %{}),
        entry("crm.page_companies", :query, %{}),
        entry("crm.company_directory_totals", :query, %{}),
        entry("crm.search_companies", :query, %{term: "Air"}),
        entry("crm.find_company", :query, %{company_id: "company-1"}),
        entry("crm.add_person", :command, %{}),
        entry("crm.edit_person", :command, %{person_id: "person-1"}),
        entry("crm.move_person_to_company", :command, %{person_id: "person-1"}),
        entry("crm.delete_person", :command, %{person_id: "person-1"}),
        entry("crm.restore_person", :command, %{person_id: "person-1"}),
        entry("crm.destroy_person", :command, %{person_id: "person-1"}),
        entry("crm.list_people", :query, %{}),
        entry("crm.page_people", :query, %{}),
        entry("crm.search_people", :query, %{term: "Brian"}),
        entry("crm.find_person", :query, %{person_id: "person-1"}),
        entry("crm.create_opportunity", :command, %{name: "Renewal"}),
        entry("crm.edit_opportunity", :command, %{opportunity_id: "opportunity-1"}),
        entry("crm.move_opportunity", :command, %{
          opportunity_id: "opportunity-1",
          stage: "meeting"
        }),
        entry("crm.assign_opportunity_owner", :command, %{opportunity_id: "opportunity-1"}),
        entry("crm.delete_opportunity", :command, %{opportunity_id: "opportunity-1"}),
        entry("crm.restore_opportunity", :command, %{opportunity_id: "opportunity-1"}),
        entry("crm.destroy_opportunity", :command, %{opportunity_id: "opportunity-1"}),
        entry("crm.list_opportunities", :query, %{}),
        entry("crm.opportunities_of_person", :query, %{person_id: "person-1"}),
        entry("crm.search_opportunities", :query, %{term: "Renewal"}),
        entry("crm.find_opportunity", :query, %{opportunity_id: "opportunity-1"}),
        entry("crm.create_note", :command, %{title: "Kick-off"}),
        entry("crm.edit_note", :command, %{note_id: "note-1"}),
        entry("crm.link_note", :command, Map.put(link, :note_id, "note-1")),
        entry("crm.unlink_note", :command, Map.put(link, :note_id, "note-1")),
        entry("crm.delete_note", :command, %{note_id: "note-1"}),
        entry("crm.restore_note", :command, %{note_id: "note-1"}),
        entry("crm.destroy_note", :command, %{note_id: "note-1"}),
        entry("crm.notes_of_record", :query, %{record_id: "company-1"}),
        entry("crm.find_note", :query, %{note_id: "note-1"}),
        entry("crm.list_notes", :query, %{}),
        entry("crm.create_task", :command, %{title: "Call"}),
        entry("crm.edit_task", :command, %{task_id: "task-1"}),
        entry("crm.change_task_status", :command, %{task_id: "task-1", status: "done"}),
        entry("crm.assign_task", :command, %{task_id: "task-1"}),
        entry("crm.link_task", :command, Map.put(link, :task_id, "task-1")),
        entry("crm.unlink_task", :command, Map.put(link, :task_id, "task-1")),
        entry("crm.delete_task", :command, %{task_id: "task-1"}),
        entry("crm.restore_task", :command, %{task_id: "task-1"}),
        entry("crm.destroy_task", :command, %{task_id: "task-1"}),
        entry("crm.tasks_of_record", :query, %{record_id: "company-1"}),
        entry("crm.tasks_of_assignee", :query, %{assignee_id: "member-1"}),
        entry("crm.list_tasks", :query, %{}),
        entry("crm.page_tasks", :query, %{}),
        entry("crm.search_tasks", :query, %{term: "Renewal"}),
        entry("crm.find_task", :query, %{task_id: "task-1"}),
        entry("crm.timeline", :query, %{record_id: "company-1"}),
        entry("crm.connect_account", :command, %{provider: "google", handle: "tim@apple.dev"}),
        entry("crm.configure_mail", :command, %{connected_account_id: "account-1"}),
        entry("crm.configure_calendar", :command, %{connected_account_id: "account-1"}),
        entry("crm.disconnect_account", :command, %{connected_account_id: "account-1"}),
        entry("crm.block_handle", :command, %{handle: "@spam.example"}),
        entry("crm.unblock_handle", :command, %{blocklist_entry_id: "entry-1"}),
        entry("crm.connected_accounts_of_member", :query, %{owner_id: "member-1"}),
        entry("crm.blocklist_of_member", :query, %{owner_id: "member-1"}),
        {"crm.last_contacts", &last_contacts/1},
        entry("crm.link_thread", :command, Map.put(link, :message_thread_id, "thread-1")),
        entry("crm.unlink_thread", :command, Map.put(link, :message_thread_id, "thread-1")),
        entry("crm.emails_of_record", :query, %{record_id: "company-1"}),
        entry("crm.threads_linked_to_record", :query, %{record_id: "company-1"}),
        entry("crm.link_meeting", :command, Map.put(link, :calendar_event_id, "event-1")),
        entry("crm.unlink_meeting", :command, Map.put(link, :calendar_event_id, "event-1")),
        entry("crm.meetings_of_record", :query, %{record_id: "company-1"}),
        entry("crm.attach_file", :command, %{file_id: "file-1", name: "a.pdf", company_id: "c-1"}),
        entry("crm.rename_attachment", :command, %{attachment_id: "a-1", name: "b.pdf"}),
        entry("crm.delete_attachment", :command, %{attachment_id: "a-1"}),
        entry("crm.restore_attachment", :command, %{attachment_id: "a-1"}),
        entry("crm.destroy_attachment", :command, %{attachment_id: "a-1"}),
        entry("crm.attachments_of_record", :query, %{record_id: "company-1"}),
        entry("crm.find_attachment", :query, %{attachment_id: "a-1"}),
        entry("crm.create_dashboard", :command, %{title: "Pipeline"}),
        entry("crm.edit_dashboard", :command, %{dashboard_id: "d-1", layout: %{widgets: []}}),
        entry("crm.delete_dashboard", :command, %{dashboard_id: "d-1"}),
        entry("crm.restore_dashboard", :command, %{dashboard_id: "d-1"}),
        entry("crm.destroy_dashboard", :command, %{dashboard_id: "d-1"}),
        entry("crm.list_dashboards", :query, %{}),
        entry("crm.find_dashboard", :query, %{dashboard_id: "d-1"}),
        entry("crm.create_list", :command, %{name: "Customers"}),
        entry("crm.rename_list", :command, %{list_id: "l-1", name: "x"}),
        entry("crm.add_to_list", :command, %{list_id: "l-1", person_id: "p-1"}),
        entry("crm.remove_from_list", :command, %{list_id: "l-1", person_id: "p-1"}),
        entry("crm.create_campaign", :command, %{name: "Launch"}),
        entry("crm.edit_campaign", :command, %{campaign_id: "c-1", name: "Launch"}),
        entry("crm.schedule_campaign", :command, %{
          campaign_id: "c-1",
          send_at: "2026-11-01T09:00:00Z"
        }),
        entry("crm.unschedule_campaign", :command, %{campaign_id: "c-1"}),
        entry("crm.cancel_campaign", :command, %{campaign_id: "c-1"}),
        entry("crm.resubscribe_person", :command, %{person_id: "p-1"}),
        entry("crm.list_lists", :query, %{}),
        entry("crm.find_list", :query, %{list_id: "l-1"}),
        entry("crm.list_campaigns", :query, %{}),
        entry("crm.find_campaign", :query, %{campaign_id: "c-1"}),
        entry("crm.deliveries_of_campaign", :query, %{campaign_id: "c-1"}),
        entry("crm.suppressed_people", :query, %{}),
        entry("crm.create_workflow", :command, %{name: "Follow up"}),
        entry("crm.rename_workflow", :command, %{workflow_id: "w-1", name: "x"}),
        entry("crm.trigger_workflow", :command, %{workflow_id: "w-1"}),
        entry("crm.draft_version", :command, %{
          workflow_id: "w-1",
          trigger: %{kind: "manual"},
          steps: []
        }),
        entry("crm.edit_version", :command, %{
          version_id: "v-1",
          trigger: %{kind: "manual"},
          steps: []
        }),
        entry("crm.activate_workflow", :command, %{version_id: "v-1"}),
        entry("crm.deactivate_workflow", :command, %{version_id: "v-1"}),
        entry("crm.archive_version", :command, %{version_id: "v-1"}),
        entry("crm.list_workflows", :query, %{}),
        entry("crm.find_workflow", :query, %{workflow_id: "w-1"}),
        entry("crm.versions_of_workflow", :query, %{workflow_id: "w-1"}),
        entry("crm.runs_of_workflow", :query, %{workflow_id: "w-1"})
      ])

    assert_every_entry_refuses(contracts(), entries)
  end

  defp last_contacts(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get(
      "/api/queries/crm.last_contacts?kind=company&record_ids=company-1&record_ids=company-2"
    )
  end
end
