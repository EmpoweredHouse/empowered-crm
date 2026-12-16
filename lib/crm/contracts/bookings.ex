defmodule Crm.Contracts.Bookings do
  @moduledoc """
  A member enters the permanent nonpersonal number of an accepted order from the
  organization's register. Never generate, import or look up a number. Reserve it
  forever, even after withdrawal or erasure. An opportunity can have several orders.
  No stage, estimate, delivery or annual revenue establishes an order.

  Require a direct unrestricted human grant for each action and every prerequisite.
  For orders check list and find for both companies and opportunities. Writes also
  require edit_opportunity and find_booking on the recorded and proposed sources.
  Confirmation, correction and setting annual days require find_booking_day_benchmark.
  Annual days come from the approved operating plan for January 1 through December 31.
  Retain every business-only revision with its source code. Never use example defaults.
  No delegation, automation or implicit administrator access. Recheck before lookup,
  disclosure, retry and reuse. Deny missing grants before revealing even existence.
  Replay a receipt only for the same authorized actor, action, key and exact input.
  Keep evidence out of shared views, workflows, dashboards, AI and timeline payloads.

  Under the append lock reconcile streams and projections. Compare full versions
  including trash and restore. Require an active linked proposed pair. Correction
  checks both active pairs and can repair an obsolete link. Withdrawal checks the
  recorded pair even after relinking. Never move attribution on link edits alone.
  Quarantine mismatches and withhold affected totals. Replace all lines at once.

  Order and line IDs use 1 to 64 lowercase ASCII letters, digits or hyphens.
  Accept a closed format 1 lines_json object of at most 65536 bytes with 1 to 100
  lines. Reject duplicate keys, nulls, unknown fields and free text. Each line
  has line_id, kind, starts_on (ISO date), basis, amount_micros (nonnegative signed
  64-bit integer), currency_code (policy 1) and term. A fixed_project is monthly
  and fixed. Each ta_position is full time, monthly or daily. Fixed terms require
  integer months from 0 to 1200. Indefinite positions omit months. Only daily
  positions require benchmark_revision. Delivery can start in the future.

  The host supplies the UTC business date, validation results, stream versions,
  rule version and a new subject for each evidence revision. Seal effective_date,
  exact lines_json bytes, parsed terms and benchmark pins together. Keep each
  revision indexed by its own source pair. Never store plaintext in logs, audit,
  retry data or projections. Corrections and withdrawals can retain old encrypted
  evidence indefinitely. Trash hides it. Restore rechecks access and links.
  Destroy drops all affected payloads immediately and queues erasure of their
  original keys. Preserve opaque reservations and audit metadata. Replay in order,
  advancing even an erased head without resurrecting older values or keys.

  Count only current confirmations effective by the UTC cut until withdrawal,
  including completed work. Cap fixed months at twelve and use twelve for indefinite
  positions. Multiply monthly rates by those months. Multiply daily rates by the
  pinned starting year's days and those months, then divide by twelve exactly.
  Only a reviewed correction can replace a missing or obsolete benchmark pin.
  Never default or silently update a benchmark. Keep original currencies separate.
  Convert each line once under policy 1, ties to even, using one local ECB table
  when needed. Show its publication date, delay and refresh failure separately.
  Never mix dates, infer rates or add forecasts. Confirmed zero is
  known. Proven absence is unknown. Missing inputs, fractional source millionths
  or overflow mean incomplete. Uncertain access, lifecycle or integrity means
  unavailable. Only a known complete result carries a total.

  Pin the authorized scope, UTC cut, position, order and source revisions, lifecycle,
  rule, benchmarks, metric version and revision, reporting revision and policy,
  observation ID, digest, publication date and warning flags. Restart changed pages.
  Explain history only from those pins with current access and unerased evidence.
  Never fetch or substitute today's data on replay. No backfill or template activation.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :pipeline, id: "crm.bookings"

  consumes(Crm.Contracts.Companies, [:deleted, :restored, :destroyed],
    as: [deleted: :company_deleted, restored: :company_restored, destroyed: :company_destroyed]
  )

  consumes(Crm.Contracts.Opportunities, [:details_changed, :deleted, :restored, :destroyed],
    as: [
      details_changed: :opportunity_details_changed,
      deleted: :opportunity_deleted,
      restored: :opportunity_restored,
      destroyed: :opportunity_destroyed
    ]
  )

  aggregate :booking, "Accepted source order" do
    identity(:booking_id)

    state do
      field(:revision, :integer, default: 0)
      field(:confirmed, :boolean, default: false)
      field(:company_id, {:id, :company}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    invariant(:booking_confirmation_required, "The member explicitly attests to the order action")

    invariant(
      :booking_identity_available,
      "Only a canonical source number never used here may identify a new order"
    )

    invariant(
      :booking_source_valid,
      "Verify active sources and their binding, including the recorded pair on a change"
    )

    invariant(
      :booking_versions_current,
      "Every reviewed stream version must still match, including prior sources after restoration"
    )

    invariant(
      :booking_revision_current,
      "The reviewed revision must match the order, starting at zero"
    )

    invariant(
      :booking_is_confirmed,
      "Only a current confirmed order can be replaced or withdrawn"
    )

    invariant(
      :booking_terms_valid,
      "Require a nonfuture confirmation date and valid bounded terms with distinct line identifiers"
    )

    invariant(
      :booking_benchmark_current,
      "Each daily position must pin the reviewed revision for its start year, zero only if missing"
    )

    command :confirm_booking, "Confirm an accepted source order",
      by: :member,
      emits: :booking_confirmed,
      rejects: [
        :booking_confirmation_required,
        :booking_identity_available,
        :booking_source_valid,
        :booking_versions_current,
        :booking_revision_current,
        :booking_terms_valid,
        :booking_benchmark_current
      ],
      source: "GRO-72 v2" do
      field(:expected_revision, :integer)
      field(:opportunity_id, {:id, :opportunity})
      field(:company_id, {:id, :company})
      field(:expected_opportunity_version, :integer)
      field(:expected_company_version, :integer)
      field(:confirmed, :boolean)
      field(:effective_date, :date)
      field(:lines_json, :string, personal: :subject_id)
      field(:source_valid, :boolean, supplied_by: :host)
      field(:company_version, :integer, supplied_by: :host)
      field(:opportunity_version, :integer, supplied_by: :host)
      field(:business_date, :date, supplied_by: :host)
      field(:terms_valid, :boolean, supplied_by: :host)
      field(:benchmark_current, :boolean, supplied_by: :host)
      field(:subject_id, :id, subject: :booking_evidence, supplied_by: :host)
      field(:evidence_json, :string, personal: :subject_id, supplied_by: :host)
      field(:rule_version, :integer, supplied_by: :host)
    end

    command :correct_booking, "Replace the entire confirmed order",
      by: :member,
      emits: :booking_corrected,
      rejects: [
        :booking_confirmation_required,
        :booking_is_confirmed,
        :booking_source_valid,
        :booking_versions_current,
        :booking_revision_current,
        :booking_terms_valid,
        :booking_benchmark_current
      ],
      source: "GRO-72 v2" do
      field(:expected_revision, :integer)
      field(:opportunity_id, {:id, :opportunity})
      field(:company_id, {:id, :company})
      field(:expected_opportunity_version, :integer)
      field(:expected_company_version, :integer)
      field(:confirmed, :boolean)
      field(:effective_date, :date)
      field(:lines_json, :string, personal: :subject_id)
      field(:expected_prior_opportunity_version, :integer)
      field(:expected_prior_company_version, :integer)
      field(:reason, {:enum, [:terms, :attribution, :benchmark]})
      field(:source_valid, :boolean, supplied_by: :host)
      field(:company_version, :integer, supplied_by: :host)
      field(:opportunity_version, :integer, supplied_by: :host)
      field(:prior_company_version, :integer, supplied_by: :host)
      field(:prior_opportunity_version, :integer, supplied_by: :host)
      field(:business_date, :date, supplied_by: :host)
      field(:terms_valid, :boolean, supplied_by: :host)
      field(:benchmark_current, :boolean, supplied_by: :host)
      field(:subject_id, :id, subject: :booking_evidence, supplied_by: :host)
      field(:evidence_json, :string, personal: :subject_id, supplied_by: :host)
      field(:rule_version, :integer, supplied_by: :host)
    end

    command :withdraw_booking, "Withdraw the confirmed order permanently",
      by: :member,
      emits: :booking_withdrawn,
      rejects: [
        :booking_confirmation_required,
        :booking_is_confirmed,
        :booking_source_valid,
        :booking_versions_current,
        :booking_revision_current
      ],
      source: "GRO-72 v2" do
      field(:expected_revision, :integer)
      field(:opportunity_id, {:id, :opportunity})
      field(:company_id, {:id, :company})
      field(:expected_opportunity_version, :integer)
      field(:expected_company_version, :integer)
      field(:confirmed, :boolean)
      field(:reason, {:enum, [:cancelled, :error, :duplicate]})
      field(:source_valid, :boolean, supplied_by: :host)
      field(:company_version, :integer, supplied_by: :host)
      field(:opportunity_version, :integer, supplied_by: :host)
    end

    event :booking_confirmed, "Source order confirmed", source: "GRO-72 v2" do
      field(:revision, :integer)
      field(:company_id, {:id, :company})
      field(:opportunity_id, {:id, :opportunity})
      field(:company_version, :integer)
      field(:opportunity_version, :integer)
      field(:subject_id, :id, subject: :booking_evidence)
      field(:evidence_json, :string, personal: :subject_id)
      field(:rule_version, :integer)
    end

    event :booking_corrected, "Confirmed order corrected", source: "GRO-72 v2" do
      field(:revision, :integer)
      field(:company_id, {:id, :company})
      field(:opportunity_id, {:id, :opportunity})
      field(:company_version, :integer)
      field(:opportunity_version, :integer)
      field(:subject_id, :id, subject: :booking_evidence)
      field(:evidence_json, :string, personal: :subject_id)
      field(:rule_version, :integer)
      field(:previous_revision, :integer)
      field(:prior_company_version, :integer)
      field(:prior_opportunity_version, :integer)
      field(:reason, {:enum, [:terms, :attribution, :benchmark]})
    end

    event :booking_withdrawn, "Confirmed order withdrawn", source: "GRO-72 v2" do
      field(:revision, :integer)
      field(:company_id, {:id, :company})
      field(:opportunity_id, {:id, :opportunity})
      field(:company_version, :integer)
      field(:opportunity_version, :integer)
      field(:previous_revision, :integer)
      field(:reason, {:enum, [:cancelled, :error, :duplicate]})
    end
  end

  aggregate :booking_day_benchmark, "Annual billable days per full-time position" do
    identity(:benchmark_id)

    state do
      field(:revision, :integer, default: 0)
    end

    invariant(
      :booking_benchmark_valid,
      "Confirm a four-digit year, one to its actual number of days and a bounded business source code"
    )

    invariant(
      :booking_benchmark_revision_current,
      "The reviewed annual revision must match this year, starting at zero"
    )

    command :set_booking_day_benchmark, "Set the annual full-time billable days",
      by: :metric_admin,
      emits: :booking_day_benchmark_set,
      rejects: [:booking_benchmark_valid, :booking_benchmark_revision_current],
      source: "GRO-72 v2" do
      field(:expected_revision, :integer)
      field(:annual_days, :integer)
      field(:source_code, :string)
      field(:confirmed, :boolean)
    end

    event :booking_day_benchmark_set, "Annual full-time billable days set", source: "GRO-72 v2" do
      field(:revision, :integer)
      field(:annual_days, :integer)
      field(:unit, {:enum, [:day]})
      field(:source_code, :string)
      field(:from, :date)
      field(:through, :date)
    end
  end

  read_model :booking_register, "Order heads and revision evidence indexed by original sources",
    delivery: :in_transaction,
    projects: [
      :booking_confirmed,
      :booking_corrected,
      :booking_withdrawn,
      :company_deleted,
      :company_restored,
      :company_destroyed,
      :opportunity_details_changed,
      :opportunity_deleted,
      :opportunity_restored,
      :opportunity_destroyed
    ] do
    field(:booking_id, {:id, :booking})
    field(:revision, :integer)
    field(:position, :integer)
    field(:company_id, {:id, :company})
    field(:opportunity_id, {:id, :opportunity})
    field(:status, {:enum, [:confirmed, :withdrawn]})
    field(:subject_id, :id, subject: :booking_evidence)
    field(:evidence_json, :string, personal: :subject_id, optional: true)
  end

  effect(
    :erase_destroyed_booking_evidence,
    "Erase each revision key owned by the destroyed source",
    handles: [:company_destroyed, :opportunity_destroyed],
    delivery: :at_least_once,
    idempotency: [key: :event_id, owner: :self],
    source: "GRO-72 v2"
  )

  read_model :booking_day_benchmarks, "Immutable annual benchmarks and current revision per year",
    delivery: :in_transaction,
    projects: [:booking_day_benchmark_set] do
    field(:benchmark_id, {:id, :booking_day_benchmark})
    field(:revision, :integer)
    field(:annual_days, :integer)
    field(:unit, {:enum, [:day]})
    field(:source_code, :string)
    field(:from, :date)
    field(:through, :date)
  end

  read_model :current_booking, "Authorized order with current source versions", projects: [] do
    field(:booking_id, {:id, :booking})
    field(:status, {:enum, [:confirmed, :withdrawn]})
    field(:revision, :integer)
    field(:company_id, {:id, :company})
    field(:opportunity_id, {:id, :opportunity})
    field(:company_version, :integer)
    field(:opportunity_version, :integer)
    field(:effective_date, :date, optional: true)
    field(:lines_json, :string, optional: true)
    field(:benchmark_pins_json, :string, optional: true)
  end

  read_model :company_abv, "Annualized booking value at one authorized cut", projects: [] do
    field(:company_id, {:id, :company})
    field(:state, {:enum, [:known, :unknown, :incomplete, :unavailable]})
    field(:as_of, :date)
    field(:metric_id, {:id, :metric}, optional: true)
    field(:metric_version, :integer, optional: true)
    field(:reporting_revision, :integer, optional: true)
    field(:currency_code, :currency_code, optional: true)
    field(:total_micros, :integer, optional: true)
    field(:publication_date, :date, optional: true)
    field(:delayed, :boolean)
    field(:refresh_failed, :boolean)
  end

  query :find_booking, "Read the current authorized order",
    reads: :current_booking,
    by: :member,
    returns: :one,
    description: """
    Require unrestricted company and opportunity list and find grants.
    Reveal dated terms and benchmark pins only for the current confirmed revision.
    Return withdrawn status without terms. Never expose a subject, sealed payload or history.
    """ do
    param(:booking_id, :id)
  end

  query :find_booking_day_benchmark, "Read the current annual benchmark",
    reads: :booking_day_benchmarks,
    by: :member,
    returns: :one do
    param(:benchmark_id, :id)
  end

  read_model :company_abv_explanation, "Evidence for confirmed annualized bookings",
    projects: [] do
    field(:company_id, {:id, :company})
    field(:metric_id, {:id, :metric})
    field(:metric_version, :integer)
    field(:metric_revision, :integer)
    field(:effective_date, :date)
    field(:as_of, :timestamp)
    field(:state, {:enum, [:known, :unknown, :incomplete]})
    field(:rule_version, :integer)

    field(:lines_json, :string,
      label:
        "Ordered source lines, revisions, dates, benchmark pins, native amounts and conversion steps"
    )

    field(:reporting_revision, :integer)
    field(:policy_version, :integer, optional: true)
    field(:currency_code, :currency_code, optional: true)
    field(:total_micros, :integer, optional: true)
    field(:observation_id, {:id, :ecb_observation}, optional: true)
    field(:format_version, :integer, optional: true)
    field(:digest, :string, optional: true)
    field(:publication_date, :date, optional: true)
    field(:delayed, :boolean)
    field(:refresh_failed, :boolean)
    field(:next_cursor, :string, optional: true)
    field(:reference, :string)
    field(:expires_at, :timestamp)
  end

  query :explain_company_abv, "Explain confirmed annualized bookings",
    reads: :company_abv_explanation,
    by: :member,
    returns: :one,
    source: "GRO-245 v1",
    description: """
    Require this direct human grant and unrestricted find_company_abv with all its
    source grants and manual metric rules. Use detail including preview or table.
    Table requires a current shared Companies view and matching column. Recheck
    both for a linked preview. Return up to 100 lines per page at the original
    cut. Recheck all sources for each page and replay. No totals grant implied.
    """ do
    param(:company_id, {:id, :company})
    param(:surface, {:enum, [:detail, :table]})
    param(:view_id, {:id, :workspace_directory_view}, optional: true)
    param(:reference, :string, optional: true)
    param(:cursor, :string, optional: true)
  end

  query :find_company_abv, "Read a company's annualized booking value",
    reads: :company_abv,
    by: :member,
    returns: :one,
    description: """
    Require list and find for companies, opportunities and metrics, find_booking,
    find_booking_day_benchmark and find_reporting_currency. Require an effective,
    enabled active manual company money metric with key abv, explicit grants and
    the requested detail or table surface. Recheck shared view rights and column
    binding where applicable. Calculate in one snapshot. Return no raw orders,
    counts or partial totals. Keep order capture independent of display.
    """ do
    param(:company_id, {:id, :company})
    param(:surface, :string)
  end

  read_model :company_abv_summary, "Company coverage and annualized booking value",
    projects: [] do
    field(:dimension, {:enum, [:footer, :owner, :icp, :industry_id]},
      label: "One footer even for zero matches, then observed groups in stable key order"
    )

    field(:account_owner_id, {:id, :workspace_member},
      optional: true,
      label: "Owner group only, absent for unassigned"
    )

    field(:icp, :boolean, optional: true, label: "ICP group only, false differs from unknown")

    field(:industry_id, :id,
      optional: true,
      label: "Direct industry group only, absent for unassigned"
    )

    field(:company_count, :integer, label: "Distinct matching companies before pagination")
    field(:known_count, :integer, label: "Companies with complete ABV, including zero")
    field(:unknown_count, :integer, label: "Companies without eligible confirmed orders")

    field(:incomplete_count, :integer,
      label: "Companies missing inputs, rates or exact representable ABV"
    )

    field(:source_by_currency, {:list, :money},
      label: "Known annualized lines by original currency, retained independently of FX"
    )

    field(:source_incomplete, :boolean,
      label: "Some source amounts or currency sums could not be calculated"
    )

    field(:state, {:enum, [:known, :unknown, :incomplete]},
      label: "Known only with full coverage, unknown without orders, otherwise incomplete"
    )

    field(:as_of, :date, label: "UTC business date shared by the page, groups and footer")

    field(:currency_code, :currency_code,
      optional: true,
      label: "Organization reporting currency"
    )

    field(:known_subtotal_micros, :integer,
      optional: true,
      label: "Reporting subtotal of known companies only when coverage is partial"
    )

    field(:total_micros, :integer,
      optional: true,
      label: "Complete reporting sum only when known"
    )

    field(:publication_date, :date,
      optional: true,
      label: "Latest verified local ECB publication shared across all required conversions"
    )

    field(:delayed, :boolean, label: "Required publication is delayed")
    field(:refresh_failed, :boolean, label: "Refresh failed for required conversion")
  end

  query :company_abv_totals, "Sum confirmed annualized bookings across matching companies",
    reads: :company_abv_summary,
    by: :member,
    source: "GRO-81 v1",
    description: """
    Require direct unrestricted grants for this read, page_companies, find_company_abv
    and all its sources, independently of directory totals. Recheck view, column and
    source rights and effective active enabled manual company abv money metric with
    explicit grants, table and sum. Hide counts and sums on access or integrity failure.
    Reject duplicate inputs. Use one unpaged page_companies snapshot. Convert each eligible line once under policy 1.
    Restart at page one on material change.
    """ do
    param(:q, :string,
      optional: true,
      label: "Literal case-insensitive company name search up to 128 UTF-8 bytes"
    )

    param(:filter, :string,
      optional: true,
      label:
        "Directory JSON up to 4,096 UTF-8 bytes. Any invalid or unauthorized branch, even under OR, yields no summary. Active parents include archived descendants once. Pause direct archived filters."
    )

    param(:in_trash, :boolean,
      optional: true,
      label: "Default false. Return no summary for trash"
    )

    param(:group_by, {:enum, [:owner, :icp, :industry_id]},
      optional: true,
      label:
        "Omit for footer only. Require list_company_qualifications and complete data for ICP or industry. Industry also requires get_industry_tree and the current tree."
    )
  end

  scenario "A member confirms a sourced November to February project once", actor: :member do
    command(:confirm_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 0,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    expect(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })
  end

  scenario "A reviewed replacement corrects the term without adding a second order",
    actor: :member do
    given(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })

    command(:correct_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 1,
      expected_prior_opportunity_version: 3,
      expected_prior_company_version: 2,
      prior_opportunity_version: 3,
      prior_company_version: 2,
      reason: :terms,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-2",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":5}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    expect(:booking_corrected, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-2",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":5}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}],"benchmark_pins":[]}|,
      rule_version: 1,
      prior_company_version: 2,
      prior_opportunity_version: 3,
      reason: :terms,
      revision: 2,
      previous_revision: 1
    })
  end

  scenario "A member withdraws the current booking and reserves its identifier", actor: :member do
    given(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })

    command(:withdraw_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 1,
      reason: :cancelled
    })

    expect(:booking_withdrawn, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      reason: :cancelled,
      revision: 2,
      previous_revision: 1
    })
  end

  scenario "A metric administrator records a sourced annual full-time day benchmark",
    actor: :metric_admin do
    command(:set_booking_day_benchmark, %{
      benchmark_id: "2026",
      expected_revision: 0,
      annual_days: 227,
      source_code: "plan-2026",
      confirmed: true
    })

    expect(:booking_day_benchmark_set, %{
      benchmark_id: "2026",
      revision: 1,
      annual_days: 227,
      unit: :day,
      source_code: "plan-2026",
      from: "2026-01-01",
      through: "2026-12-31"
    })
  end

  scenario "confirm_booking refuses an unchecked confirmation", actor: :member do
    command(:confirm_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: false,
      source_valid: true,
      expected_revision: 0,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    rejected(:booking_confirmation_required)
  end

  scenario "confirm_booking refuses a previously used source order ID even on a different opportunity",
    actor: :member do
    given(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })

    command(:confirm_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-2",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 0,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-2",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    rejected(:booking_identity_available)
  end

  scenario "confirm_booking refuses an opportunity linked to another company", actor: :member do
    command(:confirm_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: false,
      expected_revision: 0,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    rejected(:booking_source_valid)
  end

  scenario "correct_booking refuses a stale prior company version after restore",
    actor: :member do
    given(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })

    command(:correct_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 4,
      expected_opportunity_version: 3,
      expected_company_version: 4,
      confirmed: true,
      source_valid: true,
      expected_revision: 1,
      expected_prior_opportunity_version: 3,
      expected_prior_company_version: 2,
      prior_opportunity_version: 3,
      prior_company_version: 4,
      reason: :terms,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-2",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":5}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    rejected(:booking_versions_current)
  end

  scenario "correct_booking refuses an obsolete booking revision", actor: :member do
    given(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })

    command(:correct_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 0,
      expected_prior_opportunity_version: 3,
      expected_prior_company_version: 2,
      prior_opportunity_version: 3,
      prior_company_version: 2,
      reason: :terms,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: true,
      subject_id: "evidence-2",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":5}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":5}],"benchmark_pins":[]}|,
      rule_version: 1
    })

    rejected(:booking_revision_current)
  end

  scenario "withdraw_booking refuses a second withdrawal at the current revision",
    actor: :member do
    given(:booking_confirmed, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      subject_id: "evidence-1",
      evidence_json:
        ~s|{"effective_date":"2026-10-28","lines_json":"{\\"format\\":1,\\"lines\\":[{\\"line_id\\":\\"project-1\\",\\"kind\\":\\"fixed_project\\",\\"starts_on\\":\\"2026-11-01\\",\\"basis\\":\\"monthly\\",\\"amount_micros\\":20000000000,\\"currency_code\\":\\"EUR\\",\\"term\\":\\"fixed\\",\\"months\\":4}]}","lines":[{"line_id":"project-1","kind":"fixed_project","starts_on":"2026-11-01","basis":"monthly","amount_micros":20000000000,"currency_code":"EUR","term":"fixed","months":4}],"benchmark_pins":[]}|,
      rule_version: 1,
      revision: 1
    })

    given(:booking_withdrawn, %{
      booking_id: "booking-1",
      company_id: "company-1",
      opportunity_id: "opportunity-1",
      company_version: 2,
      opportunity_version: 3,
      reason: :cancelled,
      revision: 2,
      previous_revision: 1
    })

    command(:withdraw_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 2,
      reason: :cancelled
    })

    rejected(:booking_is_confirmed)
  end

  scenario "confirm_booking refuses duplicate position IDs in a well-formed order",
    actor: :member do
    command(:confirm_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 0,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"position-1","kind":"ta_position","starts_on":"2026-11-01","basis":"monthly","amount_micros":850000000,"currency_code":"EUR","term":"fixed","months":4},{"line_id":"position-1","kind":"ta_position","starts_on":"2026-11-01","basis":"monthly","amount_micros":850000000,"currency_code":"EUR","term":"fixed","months":4}]}|,
      business_date: "2026-10-29",
      terms_valid: false,
      benchmark_current: true,
      subject_id: "evidence-1",
      evidence_json: ~s|{}|,
      rule_version: 1
    })

    rejected(:booking_terms_valid)
  end

  scenario "confirm_booking refuses a stale reviewed daily benchmark revision", actor: :member do
    command(:confirm_booking, %{
      booking_id: "booking-1",
      opportunity_id: "opportunity-1",
      company_id: "company-1",
      opportunity_version: 3,
      company_version: 2,
      expected_opportunity_version: 3,
      expected_company_version: 2,
      confirmed: true,
      source_valid: true,
      expected_revision: 0,
      effective_date: "2026-10-28",
      lines_json:
        ~s|{"format":1,"lines":[{"line_id":"position-1","kind":"ta_position","starts_on":"2026-11-01","basis":"daily","amount_micros":850000000,"currency_code":"EUR","term":"fixed","months":4,"benchmark_revision":1}]}|,
      business_date: "2026-10-29",
      terms_valid: true,
      benchmark_current: false,
      subject_id: "evidence-1",
      evidence_json: ~s|{}|,
      rule_version: 1
    })

    rejected(:booking_benchmark_current)
  end

  scenario "set_booking_day_benchmark refuses 366 days for 2026", actor: :metric_admin do
    command(:set_booking_day_benchmark, %{
      benchmark_id: "2026",
      expected_revision: 0,
      annual_days: 366,
      source_code: "plan-2026",
      confirmed: true
    })

    rejected(:booking_benchmark_valid)
  end

  scenario "set_booking_day_benchmark refuses a superseded year revision", actor: :metric_admin do
    given(:booking_day_benchmark_set, %{
      benchmark_id: "2026",
      revision: 1,
      annual_days: 227,
      unit: :day,
      source_code: "plan-2026",
      from: "2026-01-01",
      through: "2026-12-31"
    })

    command(:set_booking_day_benchmark, %{
      benchmark_id: "2026",
      expected_revision: 0,
      annual_days: 228,
      source_code: "plan-2026",
      confirmed: true
    })

    rejected(:booking_benchmark_revision_current)
  end
end
