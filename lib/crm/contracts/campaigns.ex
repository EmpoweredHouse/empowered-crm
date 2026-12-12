defmodule Crm.Contracts.Campaigns do
  @moduledoc """
  Email campaigns: a list of people, a campaign written for it and scheduled, and one delivery
  per person the campaign is sent to, through EHOS's mail API. Members build lists, write,
  schedule and cancel campaigns; the sender (`:mailer`) records what it does with each delivery
  and when a campaign starts and finishes sending; the recipients' own links (`:recipient`)
  record that a message was opened, a link clicked, and that a person unsubscribed, after which
  no campaign is sent to them until a member brings them back.

  A sent or cancelled campaign is never changed again, as Twenty holds a campaign in a terminal
  status. What a delivery's message is sent to is the person's primary email when it is sent,
  read from the directory: no address is in the log.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :campaigns, id: "crm.campaigns"

  aggregate :list, "List" do
    identity(:list_id, generated: :uuid)

    state do
      field(:members, {:list, :string}, default: [])
    end

    invariant(:member_once, "A person is on a list once")
    invariant(:only_a_member, "Only a person on a list is taken off it")

    command :create_list, "Create a list", by: :member, creates: true, emits: :created do
      field(:name, :string)
    end

    command :rename_list, "Rename a list", by: :member, emits: :renamed do
      field(:name, :string)
    end

    command :add_to_list, "Put a person on a list",
      by: :member,
      emits: :member_added,
      rejects: :member_once do
      field(:person_id, {:id, :person})
    end

    command :remove_from_list, "Take a person off a list",
      by: :member,
      emits: :member_removed,
      rejects: :only_a_member do
      field(:person_id, {:id, :person})
    end

    event :created, "List created" do
      field(:name, :string)
    end

    event :renamed, "List renamed" do
      field(:name, :string)
    end

    event :member_added, "Person put on a list" do
      field(:person_id, {:id, :person})
    end

    event :member_removed, "Person taken off a list" do
      field(:person_id, {:id, :person})
    end
  end

  aggregate :campaign, "Campaign" do
    identity(:campaign_id, generated: :uuid)

    lifecycle do
      status(:draft, "Draft")
      status(:scheduled, "Scheduled")
      status(:sending, "Sending")
      status(:sent, "Sent", final: true)
      status(:sent_with_errors, "Sent with errors", final: true)
      status(:cancelled, "Cancelled", final: true)
      initial(:draft, on: :written)
      transition(:draft, :scheduled, :scheduled)
      transition(:scheduled, :unscheduled, :draft)
      transition(:scheduled, :sending_started, :sending)
      transition(:sending, :sent, :sent)
      transition(:sending, :sent_with_errors, :sent_with_errors)
      transition([:draft, :scheduled, :sending], :cancelled, :cancelled)
    end

    invariant(:only_a_draft, "Only a draft campaign is changed or scheduled")
    invariant(:only_a_scheduled_campaign, "Only a scheduled campaign is taken back to a draft")
    invariant(:not_finished, "A sent or cancelled campaign is not changed")

    command :create_campaign, "Write a campaign",
      by: :member,
      creates: true,
      emits: :written do
      field(:name, :string)
      field(:subject, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:list_id, {:id, :list}, optional: true)
    end

    command :edit_campaign, "Change a draft campaign",
      by: :member,
      emits: :edited,
      rejects: :only_a_draft,
      from: :draft,
      or_rejects: :only_a_draft do
      field(:name, :string)
      field(:subject, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:list_id, {:id, :list}, optional: true)
    end

    command :schedule_campaign, "Schedule a campaign to be sent",
      by: :member,
      emits: :scheduled,
      rejects: [:only_a_draft, :ready],
      from: :draft,
      or_rejects: :only_a_draft do
      field(:send_at, :timestamp, label: "When it starts sending")
      field(:subject, :string, supplied_by: :host, optional: true)
      field(:text, :string, supplied_by: :host, optional: true)
      field(:list_id, {:id, :list}, supplied_by: :host, optional: true)
      constraint(:ready, "A campaign is scheduled with a subject, a text and a list")
    end

    command(:unschedule_campaign, "Take a scheduled campaign back to a draft",
      by: :member,
      emits: :unscheduled,
      rejects: :only_a_scheduled_campaign,
      from: :scheduled,
      or_rejects: :only_a_scheduled_campaign
    )

    command(:cancel_campaign, "Cancel a campaign",
      by: :member,
      emits: :cancelled,
      rejects: :not_finished,
      from: [:draft, :scheduled, :sending],
      or_rejects: :not_finished
    )

    event :written, "Campaign written" do
      field(:name, :string)
      field(:subject, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:list_id, {:id, :list}, optional: true)
    end

    event :edited, "Campaign changed" do
      field(:name, :string)
      field(:subject, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:list_id, {:id, :list}, optional: true)
    end

    event :scheduled, "Campaign scheduled" do
      field(:send_at, :timestamp)
    end

    event(:unscheduled, "Campaign taken back to a draft")
    event(:cancelled, "Campaign cancelled")

    event :sending_started, "Campaign started sending",
      recorded_by: :mailer,
      depends_on: :mail_relay do
      field(:recipients, :integer, label: "How many deliveries were queued")
    end

    event(:sent, "Campaign sent", recorded_by: :mailer, depends_on: :mail_relay)

    event(:sent_with_errors, "Campaign sent, some deliveries failing",
      recorded_by: :mailer,
      depends_on: :mail_relay
    )
  end

  aggregate :delivery, "Delivery" do
    identity(:delivery_id)

    lifecycle do
      status(:queued, "Queued")
      status(:sending, "Sending")
      # Sent ends what the sender does; a recipient's opening or clicking changes no status.
      status(:sent, "Sent", final: true)
      status(:failed, "Failed", final: true)
      status(:skipped, "Skipped", final: true)
      initial(:queued, on: :queued)
      transition(:queued, :handed_over, :sending)
      transition(:sending, :relayed, :sent)
      transition(:sending, :failed, :failed)
      transition(:queued, :skipped, :skipped)
    end

    event :queued, "Delivery queued", recorded_by: :mailer do
      field(:campaign_id, {:id, :campaign})
      field(:person_id, {:id, :person})
    end

    event :handed_over, "Delivery being sent", recorded_by: :mailer do
      field(:campaign_id, {:id, :campaign})
    end

    event :relayed, "Delivery sent",
      recorded_by: :mailer,
      depends_on: :mail_relay do
      field(:campaign_id, {:id, :campaign})
      field(:message_id, :string, optional: true, issued_by: :mail_relay)
    end

    event :failed, "Delivery failed",
      recorded_by: :mailer,
      depends_on: :mail_relay do
      field(:campaign_id, {:id, :campaign})
      field(:failure, :string, label: "Why, by its kind")
    end

    event :skipped, "Delivery skipped", recorded_by: :mailer do
      field(:campaign_id, {:id, :campaign})
      field(:reason, :skip_reason)
    end

    # The links record each of these once per delivery: the first open, the first click.
    event :message_opened, "Message opened", recorded_by: :recipient do
      field(:campaign_id, {:id, :campaign})
    end

    event :link_clicked, "Link clicked", recorded_by: :recipient do
      field(:campaign_id, {:id, :campaign})
    end
  end

  aggregate :suppression, "Suppression" do
    identity(:person_id)

    lifecycle do
      status(:unsubscribed, "Unsubscribed")
      status(:subscribed, "Subscribed again")
      initial(:unsubscribed, on: :unsubscribed)
      transition(:unsubscribed, :resubscribed, :subscribed)
      transition(:subscribed, :unsubscribed, :unsubscribed)
    end

    invariant(:only_an_unsubscribed_person, "Only a person who unsubscribed is brought back")

    command(:resubscribe_person, "Send campaigns to a person who unsubscribed again",
      by: :member,
      emits: :resubscribed,
      rejects: :only_an_unsubscribed_person,
      from: :unsubscribed,
      or_rejects: :only_an_unsubscribed_person
    )

    event :unsubscribed, "Person unsubscribed", recorded_by: :recipient do
      field(:campaign_id, {:id, :campaign}, optional: true, label: "The campaign they left from")
    end

    event(:resubscribed, "Person subscribed again")
  end

  read_model :lists, "Lists", projects: [:created, :renamed, :member_added, :member_removed] do
    field(:list_id, {:id, :list})
    field(:name, :string)
    field(:member_ids, {:list, :id})
    field(:added_at, :timestamp)
  end

  read_model :campaigns, "Campaigns",
    projects: [
      :written,
      :edited,
      :scheduled,
      :unscheduled,
      :cancelled,
      :sending_started,
      :sent,
      :sent_with_errors,
      :queued,
      :relayed,
      :failed,
      :skipped,
      :message_opened,
      :link_clicked,
      :unsubscribed
    ] do
    field(:campaign_id, {:id, :campaign})
    field(:name, :string)
    field(:subject, :string, optional: true)
    field(:body, :rich_text, optional: true)
    field(:list_id, {:id, :list}, optional: true)
    field(:status, :campaign_status)
    field(:send_at, :timestamp, optional: true)
    field(:queued, :integer)
    field(:sent, :integer)
    field(:failed, :integer)
    field(:skipped, :integer)
    field(:opened, :integer, label: "Deliveries opened")
    field(:clicked, :integer, label: "Deliveries a link was clicked in")
    field(:unsubscribed, :integer)
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
  end

  read_model :deliveries, "Deliveries",
    projects: [
      :queued,
      :handed_over,
      :relayed,
      :failed,
      :skipped,
      :message_opened,
      :link_clicked
    ] do
    field(:delivery_id, {:id, :delivery})
    field(:campaign_id, {:id, :campaign})
    field(:person_id, {:id, :person})
    field(:state, :delivery_state)
    field(:reason, :skip_reason, optional: true)
    field(:failure, :string, optional: true)
    field(:message_id, :string, optional: true)
    field(:queued_at, :timestamp)
    field(:sent_at, :timestamp, optional: true)
    field(:opened_at, :timestamp, optional: true)
    field(:clicked_at, :timestamp, optional: true)
  end

  read_model :suppressions, "Suppressions", projects: [:unsubscribed, :resubscribed] do
    field(:person_id, {:id, :person})
    field(:unsubscribed_at, :timestamp)
  end

  query(:list_lists, "Lists, by name", reads: :lists, by: :member)

  query :find_list, "A list", reads: :lists, by: :member, returns: :one do
    param(:list_id, {:id, :list})
  end

  query :list_campaigns, "Campaigns, newest first", reads: :campaigns, by: :member do
    param(:status, :campaign_status, optional: true, label: "Only the ones in this status")
  end

  query :find_campaign, "A campaign", reads: :campaigns, by: :member, returns: :one do
    param(:campaign_id, {:id, :campaign})
  end

  query :deliveries_of_campaign, "A campaign's deliveries", reads: :deliveries, by: :member do
    param(:campaign_id, {:id, :campaign})
  end

  query(:suppressed_people, "The people who unsubscribed", reads: :suppressions, by: :member)

  scenario "a member creates a list" do
    command(:create_list, %{name: "Customers"})
    expect(:created, %{name: "Customers"})
  end

  scenario "a member renames a list" do
    given(:created, %{name: "Customers"})
    command(:rename_list, %{name: "Paying customers"})
    expect(:renamed, %{name: "Paying customers"})
  end

  scenario "a member puts a person on a list" do
    given(:created, %{name: "Customers"})
    command(:add_to_list, %{person_id: "person-brian"})
    expect(:member_added, %{person_id: "person-brian"})
  end

  scenario "a person is on a list once" do
    given(:created, %{name: "Customers"})
    given(:member_added, %{person_id: "person-brian"})
    command(:add_to_list, %{person_id: "person-brian"})
    rejected(:member_once)
  end

  scenario "a member takes a person off a list" do
    given(:created, %{name: "Customers"})
    given(:member_added, %{person_id: "person-brian"})
    command(:remove_from_list, %{person_id: "person-brian"})
    expect(:member_removed, %{person_id: "person-brian"})
  end

  scenario "a person not on a list is not taken off it" do
    given(:created, %{name: "Customers"})
    command(:remove_from_list, %{person_id: "person-brian"})
    rejected(:only_a_member)
  end

  scenario "a member writes a campaign" do
    command(:create_campaign, %{name: "Launch", subject: "We launched", list_id: "list-1"})
    expect(:written, %{name: "Launch"})
  end

  scenario "a member changes a draft" do
    given(:written, %{name: "Launch"})
    command(:edit_campaign, %{name: "Launch", subject: "We launched"})
    expect(:edited, %{subject: "We launched"})
  end

  scenario "a scheduled campaign is not changed" do
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    command(:edit_campaign, %{name: "Relaunch"})
    rejected(:only_a_draft)
  end

  scenario "a member schedules a campaign that is ready" do
    given(:written, %{name: "Launch"})

    command(:schedule_campaign, %{
      send_at: "2026-11-01T09:00:00Z",
      subject: "We launched",
      text: "Hello",
      list_id: "list-1"
    })

    expect(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
  end

  scenario "a campaign without a list is not scheduled" do
    given(:written, %{name: "Launch"})

    command(:schedule_campaign, %{
      send_at: "2026-11-01T09:00:00Z",
      subject: "We launched",
      text: "Hi"
    })

    rejected(:ready)
  end

  scenario "a member takes a scheduled campaign back to a draft" do
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    command(:unschedule_campaign)
    expect(:unscheduled)
  end

  scenario "a draft is not taken back to a draft" do
    given(:written, %{name: "Launch"})
    command(:unschedule_campaign)
    rejected(:only_a_scheduled_campaign)
  end

  scenario "a member cancels a campaign while it sends" do
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    given(:sending_started, %{recipients: 2})
    command(:cancel_campaign)
    expect(:cancelled)
  end

  scenario "a member cancels a draft" do
    given(:written, %{name: "Launch"})
    command(:cancel_campaign)
    expect(:cancelled)
  end

  scenario "a member cancels a scheduled campaign" do
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    command(:cancel_campaign)
    expect(:cancelled)
  end

  scenario "a sent campaign is not cancelled" do
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    given(:sending_started, %{recipients: 1})
    given(:sent)
    command(:cancel_campaign)
    rejected(:not_finished)
  end

  scenario "the sender starts a scheduled campaign" do
    actor(:mailer)
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    record(:sending_started, %{recipients: 2})
    expect(:sending_started, %{recipients: 2})
  end

  scenario "the sender finishes a campaign" do
    actor(:mailer)
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    given(:sending_started, %{recipients: 1})
    record(:sent)
    expect(:sent)
  end

  scenario "the sender finishes a campaign some of whose deliveries failed" do
    actor(:mailer)
    given(:written, %{name: "Launch"})
    given(:scheduled, %{send_at: "2026-11-01T09:00:00Z"})
    given(:sending_started, %{recipients: 2})
    record(:sent_with_errors)
    expect(:sent_with_errors)
  end

  scenario "the sender queues a delivery" do
    actor(:mailer)
    record(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    expect(:queued, %{person_id: "person-brian"})
  end

  scenario "the sender sends a delivery" do
    actor(:mailer)
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    record(:handed_over, %{campaign_id: "c-1"})
    expect(:handed_over)
  end

  scenario "the relay took a delivery" do
    actor(:mailer)
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    given(:handed_over, %{campaign_id: "c-1"})
    record(:relayed, %{campaign_id: "c-1", message_id: "<m-1@relay>"})
    expect(:relayed)
  end

  scenario "a delivery failed" do
    actor(:mailer)
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    given(:handed_over, %{campaign_id: "c-1"})
    record(:failed, %{campaign_id: "c-1", failure: "beyond_agreement"})
    expect(:failed)
  end

  scenario "a delivery to someone who unsubscribed is skipped" do
    actor(:mailer)
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    record(:skipped, %{campaign_id: "c-1", reason: :unsubscribed})
    expect(:skipped, %{reason: :unsubscribed})
  end

  scenario "a recipient opens the message" do
    actor(:recipient)
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    given(:handed_over, %{campaign_id: "c-1"})
    given(:relayed, %{campaign_id: "c-1"})
    record(:message_opened, %{campaign_id: "c-1"})
    expect(:message_opened)
  end

  scenario "a recipient clicks a link" do
    actor(:recipient)
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "person-brian"})
    given(:handed_over, %{campaign_id: "c-1"})
    given(:relayed, %{campaign_id: "c-1"})
    record(:link_clicked, %{campaign_id: "c-1"})
    expect(:link_clicked)
  end

  scenario "a recipient unsubscribes" do
    actor(:recipient)
    record(:unsubscribed, %{person_id: "person-brian", campaign_id: "c-1"})
    expect(:unsubscribed)
  end

  scenario "a member brings back a person who unsubscribed" do
    given(:unsubscribed, %{person_id: "person-brian"})
    command(:resubscribe_person)
    expect(:resubscribed)
  end

  scenario "a person subscribed is not brought back" do
    given(:unsubscribed, %{person_id: "person-brian"})
    given(:resubscribed)
    command(:resubscribe_person)
    rejected(:only_an_unsubscribed_person)
  end

  scenario "the lists, by name" do
    given(:created, %{list_id: "list-b", name: "Prospects"})
    given(:created, %{list_id: "list-a", name: "Customers"})
    given(:member_added, %{list_id: "list-a", person_id: "person-brian"})
    query(:list_lists)
    answers([%{name: "Customers", member_ids: ["person-brian"]}, %{name: "Prospects"}])
  end

  scenario "one list" do
    given(:created, %{list_id: "list-a", name: "Customers"})
    query(:find_list, %{list_id: "list-a"})
    answers(%{name: "Customers"})
  end

  scenario "a campaign counts its deliveries" do
    given(:written, %{campaign_id: "c-1", name: "Launch"})
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "p-1"})
    given(:queued, %{delivery_id: "d-2", campaign_id: "c-1", person_id: "p-2"})
    given(:relayed, %{delivery_id: "d-1", campaign_id: "c-1"})
    given(:skipped, %{delivery_id: "d-2", campaign_id: "c-1", reason: :unsubscribed})
    given(:message_opened, %{delivery_id: "d-1", campaign_id: "c-1"})
    query(:find_campaign, %{campaign_id: "c-1"})
    answers(%{queued: 2, sent: 1, skipped: 1, opened: 1})
  end

  scenario "the campaigns in a status" do
    given(:written, %{campaign_id: "c-1", name: "Launch"})
    given(:written, %{campaign_id: "c-2", name: "Follow-up"})
    given(:cancelled, %{campaign_id: "c-2"})
    query(:list_campaigns, %{status: :draft})
    answers([%{name: "Launch"}])
  end

  scenario "a campaign's deliveries" do
    given(:queued, %{delivery_id: "d-1", campaign_id: "c-1", person_id: "p-1"})
    given(:queued, %{delivery_id: "d-2", campaign_id: "c-2", person_id: "p-1"})
    query(:deliveries_of_campaign, %{campaign_id: "c-1"})
    answers([%{delivery_id: "d-1", state: :queued}])
  end

  scenario "the people who unsubscribed, and not those who came back" do
    given(:unsubscribed, %{person_id: "person-brian"})
    given(:unsubscribed, %{person_id: "person-patrick"})
    given(:resubscribed, %{person_id: "person-patrick"})
    query(:suppressed_people)
    answers([%{person_id: "person-brian"}])
  end
end
