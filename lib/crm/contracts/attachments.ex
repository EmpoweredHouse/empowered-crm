defmodule Crm.Contracts.Attachments do
  @moduledoc """
  The files members attach: Twenty's Attachment. A file is attached to exactly one record, a
  company, a person, an opportunity, a note, a task or a meeting; a meeting's recording or
  transcript is such a file. It is renamed, deleted to the trash, restored, and destroyed for
  good, by a member or 30 days after it was deleted.

  Both queries require a verified target. Reading a meeting file, including in the trash,
  requires full access to the meeting alongside the grant for that file query.

  The bytes are not in the log. The page stores them first (`Crm.Attachments.FileStore`), and
  `attach_file` claims them by `file_id`: their size and checksum, and whether they are there to
  claim, are the host's to say, so a file is at most 25 MB whoever calls. Destroying an
  attachment itself removes its claim and bytes in the same transaction.

  When a member or the trash timer destroys a company, person, opportunity, note or task,
  the same transaction removes only the active and trashed attachments proven to target
  that kind of record and that ID. A person and a company can share an ID. Destroying the
  company leaves the person's attachments intact, as it does any meeting files.

  An uncertain target leaves the claim and its file intact without delaying destruction
  of the parent. Parent cleanup deletes bytes only if the removed claims exclusively own
  the file.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :activities, id: "crm.attachments"

  consumes(Crm.Contracts.Companies, [:destroyed], as: [destroyed: :company_destroyed])
  consumes(Crm.Contracts.People, [:destroyed], as: [destroyed: :person_destroyed])
  consumes(Crm.Contracts.Opportunities, [:destroyed], as: [destroyed: :opportunity_destroyed])
  consumes(Crm.Contracts.Notes, [:destroyed], as: [destroyed: :note_destroyed])
  consumes(Crm.Contracts.Tasks, [:destroyed], as: [destroyed: :task_destroyed])

  aggregate :attachment, "Attachment" do
    identity(:attachment_id, generated: :uuid)

    lifecycle do
      status(:active, "Active")
      status(:deleted, "In the trash")
      status(:destroyed, "Destroyed for good", final: true)
      initial(:active, on: :attached)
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

    invariant(:only_an_active_attachment, "An attachment in the trash is not changed")

    invariant(
      :only_a_deleted_attachment,
      "Only an attachment in the trash is restored or destroyed"
    )

    command :attach_file, "Attach a file to a record",
      by: :member,
      creates: true,
      emits: :attached,
      rejects: [:one_target, :file_stored, :at_most_25_mb] do
      field(:file_id, :id, label: "The stored file it claims")
      field(:name, :string)
      field(:content_type, :string, optional: true)
      field(:category, :file_category, optional: true, label: "Other, unless given")
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      field(:note_id, {:id, :note}, optional: true)
      field(:task_id, {:id, :task}, optional: true)
      field(:calendar_event_id, {:id, :calendar_event}, optional: true)
      field(:size, :integer, supplied_by: :host, label: "The stored file's size, in bytes")
      field(:sha256, :string, supplied_by: :host, optional: true)

      field(:file_stored, :boolean,
        supplied_by: :host,
        label: "Whether the file is stored, and claimed by no other attachment"
      )

      constraint(
        :one_target,
        "An attachment names one record: a company, a person, an opportunity, a note, a task or a meeting"
      )

      constraint(:file_stored, "A file is attached once it is stored, and to one attachment")
      constraint(:at_most_25_mb, "A file is at most 25 MB")
    end

    command :rename_attachment, "Rename an attachment",
      by: :member,
      emits: :renamed,
      rejects: :only_an_active_attachment,
      from: :active,
      or_rejects: :only_an_active_attachment do
      field(:name, :string)
    end

    command(:delete_attachment, "Delete an attachment to the trash",
      by: :member,
      emits: :deleted,
      rejects: :only_an_active_attachment,
      from: :active,
      or_rejects: :only_an_active_attachment
    )

    command(:restore_attachment, "Restore an attachment from the trash",
      by: :member,
      emits: :restored,
      rejects: :only_a_deleted_attachment,
      from: :deleted,
      or_rejects: :only_a_deleted_attachment
    )

    command :destroy_attachment, "Destroy an attachment in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_attachment, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_attachment do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :attached, "File attached" do
      field(:file_id, :id)
      field(:name, :string)
      field(:content_type, :string, optional: true)
      field(:category, :file_category)
      field(:size, :integer)
      field(:sha256, :string, optional: true)
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      field(:note_id, {:id, :note}, optional: true)
      field(:task_id, {:id, :task}, optional: true)
      field(:calendar_event_id, {:id, :calendar_event}, optional: true)
    end

    event :renamed, "Attachment renamed" do
      field(:name, :string)
    end

    event(:deleted, "Attachment deleted to the trash")
    event(:restored, "Attachment restored from the trash")
    event(:destroyed, "Attachment destroyed for good")
  end

  # Each parent callback identifies the target field on :attached. The projected
  # record_id alone cannot distinguish the five parent kinds or exclude a meeting.
  read_model :attachments, "Attachments",
    delivery: :in_transaction,
    projects: [
      :attached,
      :renamed,
      :deleted,
      :restored,
      :destroyed,
      :company_destroyed,
      :person_destroyed,
      :opportunity_destroyed,
      :note_destroyed,
      :task_destroyed
    ] do
    field(:attachment_id, {:id, :attachment})
    field(:file_id, :id)
    field(:name, :string)
    field(:content_type, :string, optional: true)
    field(:category, :file_category)
    field(:size, :integer)
    field(:record_id, :id, label: "The record, note, task or meeting it is attached to")
    field(:attached_by, {:id, :workspace_member}, optional: true)
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  query :attachments_of_record, "Visible files of a record, newest first",
    reads: :attachments,
    by: :member do
    param(:record_id, :id,
      label: "A company, a person, an opportunity, a note, a task or a meeting"
    )

    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  query :find_attachment, "One visible attachment",
    reads: :attachments,
    by: :member,
    returns: :one do
    param(:attachment_id, {:id, :attachment})
  end

  process_manager :empty_trash, "An attachment's time in the trash" do
    correlate(:attachment_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)

    timer(:purge, "The end of its time in the trash",
      wait: {30, :day},
      issues: :destroy_attachment
    )

    ends_on(:destroyed)
  end

  scenario "a member attaches a file to a company" do
    command(:attach_file, %{
      file_id: "file-1",
      name: "contract.pdf",
      content_type: "application/pdf",
      company_id: "company-airbnb",
      size: 120_000,
      file_stored: true
    })

    expect(:attached, %{name: "contract.pdf", category: :other, size: 120_000})
  end

  scenario "a recording is attached to a meeting" do
    command(:attach_file, %{
      file_id: "file-1",
      name: "call.m4a",
      category: :audio,
      calendar_event_id: "event-1",
      size: 20_000_000,
      file_stored: true
    })

    expect(:attached, %{calendar_event_id: "event-1", category: :audio})
  end

  scenario "an attachment names one record, not two" do
    command(:attach_file, %{
      file_id: "file-1",
      name: "contract.pdf",
      company_id: "company-airbnb",
      person_id: "person-brian",
      size: 100,
      file_stored: true
    })

    rejected(:one_target)
  end

  scenario "a file is not attached before it is stored" do
    command(:attach_file, %{
      file_id: "file-1",
      name: "contract.pdf",
      company_id: "company-airbnb",
      size: 0,
      file_stored: false
    })

    rejected(:file_stored)
  end

  scenario "a file over 25 MB is not attached" do
    command(:attach_file, %{
      file_id: "file-1",
      name: "film.mp4",
      company_id: "company-airbnb",
      size: 26_214_401,
      file_stored: true
    })

    rejected(:at_most_25_mb)
  end

  scenario "a member renames an attachment" do
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    command(:rename_attachment, %{name: "contract.pdf"})
    expect(:renamed, %{name: "contract.pdf"})
  end

  scenario "an attachment in the trash is not renamed" do
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    given(:deleted)
    command(:rename_attachment, %{name: "contract.pdf"})
    rejected(:only_an_active_attachment)
  end

  scenario "a member deletes an attachment to the trash" do
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    command(:delete_attachment)
    expect(:deleted)
  end

  scenario "a member restores an attachment from the trash" do
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    given(:deleted)
    command(:restore_attachment)
    expect(:restored)
  end

  scenario "an active attachment is not restored" do
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    command(:restore_attachment)
    rejected(:only_a_deleted_attachment)
  end

  scenario "a member destroys an attachment in the trash for good" do
    actor(:member)
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    given(:deleted)
    command(:destroy_attachment)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy an attachment deleted again" do
    actor(:member)
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_attachment)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy an attachment deleted again" do
    actor(:member)
    given(:attached, %{file_id: "file-1", name: "a.pdf", category: :other, size: 1})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_attachment, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "an attachment left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{attachment_id: "attachment-1"})
    on(:purge)
    issues(:destroy_attachment, %{attachment_id: "attachment-1"})
  end

  scenario "an attachment deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{attachment_id: "attachment-1"})
    sets(:purge)
  end

  scenario "an attachment restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{attachment_id: "attachment-1"})
    on(:restored, %{attachment_id: "attachment-1"})
    cancels(:purge)
  end

  scenario "an attachment deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{attachment_id: "attachment-1"})
    given(:restored, %{attachment_id: "attachment-1"})
    on(:deleted, %{attachment_id: "attachment-1"})
    sets(:purge)
  end

  scenario "an attachment destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{attachment_id: "attachment-1"})
    on(:destroyed, %{attachment_id: "attachment-1"})
    ended(true)
  end

  scenario "the files of a company, and not those in the trash or of a destroyed record" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "contract.pdf",
      category: :text_document,
      size: 1,
      company_id: "company-airbnb"
    })

    given(:attached, %{
      attachment_id: "attachment-2",
      file_id: "file-2",
      name: "old.pdf",
      category: :text_document,
      size: 1,
      company_id: "company-airbnb"
    })

    given(:deleted, %{attachment_id: "attachment-2"})

    given(:attached, %{
      attachment_id: "attachment-3",
      file_id: "file-3",
      name: "brian.png",
      category: :image,
      size: 1,
      person_id: "person-brian"
    })

    given(:person_destroyed, %{person_id: "person-brian"})
    query(:attachments_of_record, %{record_id: "company-airbnb"})
    answers([%{attachment_id: "attachment-1", name: "contract.pdf"}])
  end

  scenario "destroying a company removes its attachment" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "brief.pdf",
      category: :text_document,
      size: 1,
      company_id: "company-1"
    })

    given(:company_destroyed, %{company_id: "company-1"})
    query(:find_attachment, %{attachment_id: "attachment-1"})
    answers(nil)
  end

  scenario "destroying a person removes its trashed attachment" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "brief.pdf",
      category: :text_document,
      size: 1,
      person_id: "person-1"
    })

    given(:deleted, %{attachment_id: "attachment-1"})
    given(:person_destroyed, %{person_id: "person-1"})
    query(:find_attachment, %{attachment_id: "attachment-1"})
    answers(nil)
  end

  scenario "destroying an opportunity removes its attachment" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "brief.pdf",
      category: :text_document,
      size: 1,
      opportunity_id: "opportunity-1"
    })

    given(:opportunity_destroyed, %{opportunity_id: "opportunity-1"})
    query(:find_attachment, %{attachment_id: "attachment-1"})
    answers(nil)
  end

  scenario "destroying a note removes its trashed attachment" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "brief.pdf",
      category: :text_document,
      size: 1,
      note_id: "note-1"
    })

    given(:deleted, %{attachment_id: "attachment-1"})
    given(:note_destroyed, %{note_id: "note-1"})
    query(:find_attachment, %{attachment_id: "attachment-1"})
    answers(nil)
  end

  scenario "destroying a task removes its attachment" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "brief.pdf",
      category: :text_document,
      size: 1,
      task_id: "task-1"
    })

    given(:task_destroyed, %{task_id: "task-1"})
    query(:find_attachment, %{attachment_id: "attachment-1"})
    answers(nil)
  end

  scenario "a company and a person with the same ID have distinct file claims" do
    given(:attached, %{
      attachment_id: "company-attachment",
      file_id: "company-file",
      name: "brief.pdf",
      category: :text_document,
      size: 1,
      company_id: "shared-id"
    })

    given(:attached, %{
      attachment_id: "person-attachment",
      file_id: "person-file",
      name: "portrait.png",
      category: :image,
      size: 1,
      person_id: "shared-id"
    })

    query(:attachments_of_record, %{record_id: "shared-id"})

    answers([
      %{attachment_id: "company-attachment", file_id: "company-file"},
      %{attachment_id: "person-attachment", file_id: "person-file"}
    ])
  end

  scenario "one attachment" do
    given(:attached, %{
      attachment_id: "attachment-1",
      file_id: "file-1",
      name: "contract.pdf",
      category: :text_document,
      size: 1,
      company_id: "company-airbnb"
    })

    query(:find_attachment, %{attachment_id: "attachment-1"})
    answers(%{name: "contract.pdf", record_id: "company-airbnb"})
  end
end
