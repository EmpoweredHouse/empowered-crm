defmodule Crm.Contracts.Notes do
  @moduledoc """
  What members write down: Twenty's Note, and its NoteTarget as links. A member writes a note,
  changes it, links it to the companies, people and opportunities it is about and unlinks it, and
  deletes it to the trash, from where it is restored. A link names exactly one record, as one
  NoteTarget row has exactly one target, and a note is linked to a record once.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :activities, id: "crm.notes"

  consumes(Crm.Contracts.Companies, [:destroyed], as: [destroyed: :company_destroyed])
  consumes(Crm.Contracts.People, [:destroyed], as: [destroyed: :person_destroyed])
  consumes(Crm.Contracts.Opportunities, [:destroyed], as: [destroyed: :opportunity_destroyed])

  aggregate :note, "Note" do
    identity(:note_id, generated: :uuid)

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
      field(:links, {:list, :string}, default: [])
    end

    invariant(
      :current_trash_period,
      "Automatic destruction requires the current deletion event and 30 full days in the trash"
    )

    invariant(:only_an_active_note, "A note in the trash is not changed")
    invariant(:only_a_deleted_note, "Only a note in the trash is restored")
    invariant(:linked_once, "A note is linked to a record once")
    invariant(:only_a_linked_record, "A note is unlinked only from a record it is linked to")

    command :create_note, "Write a note",
      by: [:member, :workflow],
      creates: true,
      emits: :created do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
    end

    command :edit_note, "Change a note",
      by: [:member, :workflow],
      emits: :edited,
      rejects: :only_an_active_note,
      from: :active,
      or_rejects: :only_an_active_note do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
    end

    command :link_note, "Link a note to a record",
      by: [:member, :workflow],
      emits: :linked,
      rejects: [:only_an_active_note, :linked_once, :one_record],
      from: :active,
      or_rejects: :only_an_active_note do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    command :unlink_note, "Unlink a note from a record",
      by: :member,
      emits: :unlinked,
      rejects: [:only_an_active_note, :only_a_linked_record, :one_record],
      from: :active,
      or_rejects: :only_an_active_note do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    command(:delete_note, "Delete a note to the trash",
      by: [:member, :workflow],
      emits: :deleted,
      rejects: :only_an_active_note,
      from: :active,
      or_rejects: :only_an_active_note
    )

    command(:restore_note, "Restore a note from the trash",
      by: :member,
      emits: :restored,
      rejects: :only_a_deleted_note,
      from: :deleted,
      or_rejects: :only_a_deleted_note
    )

    command :destroy_note, "Destroy a note in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_note, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_note do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :created, "Note written" do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
    end

    event :edited, "Note changed" do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
    end

    event :linked, "Note linked to a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    event :unlinked, "Note unlinked from a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    event(:deleted, "Note deleted to the trash")
    event(:restored, "Note restored from the trash")
    event(:destroyed, "Note destroyed for good")
  end

  # Delivered with the commands of the records it links to, so a destroyed record leaves no
  # link behind it in the same transaction.
  read_model :notes, "Notes",
    delivery: :in_transaction,
    projects: [
      :created,
      :edited,
      :linked,
      :unlinked,
      :deleted,
      :restored,
      :destroyed,
      :company_destroyed,
      :person_destroyed,
      :opportunity_destroyed
    ] do
    field(:note_id, {:id, :note})
    field(:title, :string, optional: true)
    field(:body, :rich_text, optional: true)
    field(:company_ids, {:list, :id}, label: "The companies it is linked to")
    field(:person_ids, {:list, :id}, label: "The people it is linked to")
    field(:opportunity_ids, {:list, :id}, label: "The opportunities it is linked to")
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  query :notes_of_record, "The notes of a record, newest first", reads: :notes, by: :member do
    param(:record_id, :id, label: "A company, a person or an opportunity")
  end

  query :list_notes, "Notes, newest first", reads: :notes, by: [:member, :workflow] do
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  query :find_note, "A note", reads: :notes, by: [:member, :workflow], returns: :one do
    param(:note_id, {:id, :note})
  end

  process_manager :empty_trash, "A note's time in the trash" do
    correlate(:note_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)
    timer(:purge, "The end of its time in the trash", wait: {30, :day}, issues: :destroy_note)
    ends_on(:destroyed)
  end

  scenario "a member writes a note" do
    command(:create_note, %{title: "Kick-off", body: %{markdown: "Went **well**."}})
    expect(:created, %{title: "Kick-off"})
  end

  scenario "a member changes a note" do
    given(:created, %{title: "Kick-off"})
    command(:edit_note, %{title: "Kick-off call"})
    expect(:edited, %{title: "Kick-off call"})
  end

  scenario "a note in the trash is not changed" do
    given(:created, %{title: "Kick-off"})
    given(:deleted)
    command(:edit_note, %{title: "Kick-off call"})
    rejected(:only_an_active_note)
  end

  scenario "a member links a note to a company" do
    given(:created, %{title: "Kick-off"})
    command(:link_note, %{company_id: "company-airbnb"})
    expect(:linked, %{company_id: "company-airbnb"})
  end

  scenario "a note is not linked to a record twice" do
    given(:created, %{title: "Kick-off"})
    given(:linked, %{company_id: "company-airbnb"})
    command(:link_note, %{company_id: "company-airbnb"})
    rejected(:linked_once)
  end

  scenario "a link names one record, not two" do
    given(:created, %{title: "Kick-off"})
    command(:link_note, %{company_id: "company-airbnb", person_id: "person-brian"})
    rejected(:one_record)
  end

  scenario "a member unlinks a note from a person" do
    given(:created, %{title: "Kick-off"})
    given(:linked, %{person_id: "person-brian"})
    command(:unlink_note, %{person_id: "person-brian"})
    expect(:unlinked, %{person_id: "person-brian"})
  end

  scenario "a note is not unlinked from a record it is not linked to" do
    given(:created, %{title: "Kick-off"})
    command(:unlink_note, %{person_id: "person-brian"})
    rejected(:only_a_linked_record)
  end

  scenario "an unlink names one record" do
    given(:created, %{title: "Kick-off"})
    command(:unlink_note, %{})
    rejected(:one_record)
  end

  scenario "a member deletes a note to the trash" do
    given(:created, %{title: "Kick-off"})
    command(:delete_note)
    expect(:deleted)
  end

  scenario "a member restores a note from the trash" do
    given(:created, %{title: "Kick-off"})
    given(:deleted)
    command(:restore_note)
    expect(:restored)
  end

  scenario "an active note is not restored" do
    given(:created, %{title: "Kick-off"})
    command(:restore_note)
    rejected(:only_a_deleted_note)
  end

  scenario "the notes of a company, and not those unlinked or in the trash" do
    given(:created, %{note_id: "note-1", title: "Kick-off"})
    given(:linked, %{note_id: "note-1", company_id: "company-airbnb"})
    given(:created, %{note_id: "note-2", title: "Pricing"})
    given(:linked, %{note_id: "note-2", company_id: "company-airbnb"})
    given(:unlinked, %{note_id: "note-2", company_id: "company-airbnb"})
    given(:created, %{note_id: "note-3", title: "Old"})
    given(:linked, %{note_id: "note-3", company_id: "company-airbnb"})
    given(:deleted, %{note_id: "note-3"})
    query(:notes_of_record, %{record_id: "company-airbnb"})
    answers([%{note_id: "note-1", title: "Kick-off"}])
  end

  scenario "every note, and those in the trash apart" do
    given(:created, %{note_id: "note-1", title: "Kick-off"})
    given(:created, %{note_id: "note-2", title: "Pricing"})
    given(:deleted, %{note_id: "note-2"})
    query(:list_notes, %{in_trash: true})
    answers([%{note_id: "note-2", title: "Pricing"}])
  end

  scenario "one note" do
    given(:created, %{note_id: "note-1", title: "Kick-off"})
    query(:find_note, %{note_id: "note-1"})
    answers(%{title: "Kick-off"})
  end

  scenario "a member destroys a note in the trash for good" do
    actor(:member)
    given(:created, %{title: "Kick-off"})
    given(:deleted)
    command(:destroy_note)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy a note deleted again" do
    actor(:member)
    given(:created, %{title: "Kick-off"})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_note)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy a note deleted again" do
    actor(:member)
    given(:created, %{title: "Kick-off"})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_note, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "a note not in the trash is not destroyed" do
    actor(:member)
    given(:created, %{title: "Kick-off"})
    command(:destroy_note)
    rejected(:only_a_deleted_note)
  end

  scenario "a note deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{note_id: "note-1"})
    sets(:purge)
  end

  scenario "a note restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{note_id: "note-1"})
    on(:restored, %{note_id: "note-1"})
    cancels(:purge)
  end

  scenario "a note deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{note_id: "note-1"})
    given(:restored, %{note_id: "note-1"})
    on(:deleted, %{note_id: "note-1"})
    sets(:purge)
  end

  scenario "a note left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{note_id: "note-1"})
    on(:purge)
    issues(:destroy_note, %{note_id: "note-1"})
  end

  scenario "a note destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{note_id: "note-1"})
    on(:destroyed, %{note_id: "note-1"})
    ended(true)
  end

  scenario "a record destroyed for good has no notes left" do
    given(:created, %{note_id: "note-1", title: "Kick-off"})
    given(:linked, %{note_id: "note-1", company_id: "company-airbnb"})
    given(:company_destroyed, %{company_id: "company-airbnb"})
    query(:notes_of_record, %{record_id: "company-airbnb"})
    answers([])
  end

  scenario "a workflow's step: create note" do
    actor(:workflow)
    command(:create_note, %{title: "Kick-off"})
    expect(:created)
  end

  scenario "a workflow's step: edit note" do
    actor(:workflow)
    given(:created, %{title: "Kick-off"})
    command(:edit_note, %{title: "Kick-off call"})
    expect(:edited)
  end

  scenario "a workflow's step: delete note" do
    actor(:workflow)
    given(:created, %{title: "Kick-off"})
    command(:delete_note)
    expect(:deleted)
  end

  scenario "a workflow's step: link note" do
    actor(:workflow)
    given(:created, %{title: "Kick-off"})
    command(:link_note, %{company_id: "company-1"})
    expect(:linked)
  end
end
