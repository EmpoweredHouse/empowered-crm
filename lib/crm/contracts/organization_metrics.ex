defmodule Crm.Contracts.OrganizationMetrics do
  @moduledoc """
  Settings keeps immutable business configuration only. Warn against personal
  data, secrets and customer evidence. Reserve ABV and ARR identities separately
  and leave customer annual revenue untouched. No inferred values or backfill.

  Each accepted change advances revision once. Only definition, revision and
  restoration append a definition to versions, indexed from one. The latest
  version is a draft until explicitly activated. A successor retires the prior
  active version only on activation. Each event carries the definition of its
  subject version and the resulting active version, effective date and switch.
  A switch targets the active definition even while a draft exists. Replay
  never consults today's dependencies. Retry with the same idempotency key.

  Outside Settings expose only enabled active definitions. Check the requested
  query, explicit scope, unrestricted list and find for the kind and applicable
  input grants on every read, including history, subject to erasure. No implicit
  data access for administrators. Unmapped audience presets stay off.
  Project the latest draft separately from the active definition. Never expose
  a pending draft in place of the active version. A compatible change retaining
  table support can activate even when a shared column references the metric.

  Local formula evaluation is internal and synchronous. It uses authorized
  snapshots only, reads no live records and saves no formula or result. It
  exposes no endpoint and grants no access. All formula drafts, including
  earlier versions, stay inactive. Only manual versions can activate.

  Human and assisted drafts share one validator and a closed, versioned
  expression format. Allow only typed literals, references, arithmetic,
  comparisons, conditions, minimum and maximum. Reject unknown or duplicate
  keys, invalid references, cycles and unsupported operations. Limit each
  expression to 16 KiB, 128 nodes, depth 16 and 32 distinct inputs, and each
  evaluation to 256 steps. Bound precision and intermediate size before
  costly operations. Never run supplied code, call a network or model, read
  the clock or supply implicit defaults.

  Bind each calculation to immutable versions of the expression, evaluator,
  metric and source definitions, the input value revisions, an explicit date
  and versioned parameters with unit, year, source and effective period.
  Refuse missing or conflicting required parameter versions. A new benchmark
  cannot change the result for the same authorized versions and inputs.

  Type-check and authorize every branch before evaluating only the selected
  branch. Before each use recheck metric scope and grants, unrestricted list
  and find for the record kind, applicable field lookup and value grants,
  lifecycle, versions and erasure for every input. If access or validity
  cannot be confirmed, return unavailable without a result, breakdown or
  source identity. Discard stale results and retry only after fresh
  authorization. Diagnostics omit source values and hidden identifiers.

  Use exact decimal arithmetic with explicit units and integer millionths
  for money. A percentage is a ratio (15% is 0.15, so 15% of EUR 20,000 is
  EUR 3,000). Comparisons, sums, differences, minimum and maximum require
  compatible units. Products and quotients must respect dimensions. Reject
  invalid units, money times money, mixed currencies and implicit conversion.
  Currency conversion and its rounding occur separately before evaluation
  and require explicit versioned inputs. Reject overflow and any final amount
  that cannot be expressed exactly in millionths.

  At EUR 20,000 per month, three months yield EUR 60,000 and confirmed zero
  months yield EUR 0. An authorized but never entered or cleared value needed
  by the calculation yields unknown. Division by zero is a calculation error.
  Unknown, unavailable and error never yield an amount.

  Shared Companies table columns require find_metric, directory and view grants.
  Seal only the stable ID. No private copy, label, filter, sort or formula in the
  reference. Values remain unavailable without an authorized source. On disable
  clear stale results and pause dependent views on revalidation without widening
  filters or releasing references. Serialize activation and re-enablement with
  publication, revision, withdrawal and author erasure. Only an authorized author
  can repair or withdraw. Lost editing rights can leave an indefinite block.
  Erasure releases the reference. No override or hidden publication details.
  """

  use EhosContract.Contract,
    domain: Crm.Domain,
    context: :directory,
    id: "crm.organization_metrics"

  aggregate :metric, "Organization metric" do
    identity(:metric_id)

    state do
      field(:versions, {:list, :metric_definition}, default: [])
      field(:revision, :integer, default: 0)
      field(:active_version, :integer, optional: true)
      field(:effective_date, :date, optional: true)
      field(:enabled, :boolean, default: false)
    end

    invariant(
      :unique_metric_key,
      "Each normalized key belongs to one metric in this installation, including disabled metrics"
    )

    invariant(
      :valid_metric_definition,
      "Require business metadata, valid surfaces and an aggregation compatible with the output. Reserve ABV and ARR and protect customer annual revenue"
    )

    invariant(
      :immutable_metric_identity,
      "An existing ID cannot be defined again or change its key or record kind"
    )

    invariant(
      :current_metric_revision,
      "Every change to an existing metric requires its current revision"
    )

    invariant(
      :permitted_metric_scope,
      "A read scope must map to explicit EHOS grants and cannot widen them"
    )

    invariant(
      :compatible_metric_revision,
      "A revision preserves earlier output semantics and cannot silently convert manual entries to formula results or vice versa"
    )

    invariant(
      :manual_metric_only,
      "Only a manual version can be activated here. Formula drafts remain inactive"
    )

    invariant(
      :activatable_metric_version,
      "Activation requires confirmation of the latest draft and its effective date. Enabling or disabling requires an active version"
    )

    invariant(
      :resolved_metric_dependencies,
      "Activation and re-enablement require verifiable references and table support wherever referenced. Disabling is immediate"
    )

    invariant(
      :restorable_metric_version,
      "Only an archived version of this metric can be copied into a fresh draft"
    )

    command :define_metric, "Create an inactive first draft",
      by: :metric_admin,
      emits: :definition_created,
      rejects: [
        :unique_metric_key,
        :valid_metric_definition,
        :immutable_metric_identity,
        :permitted_metric_scope
      ] do
      field(:definition, :metric_definition)
      field(:key_available, :boolean, supplied_by: :host)
    end

    command :revise_metric, "Save a successor draft without changing active policy",
      by: :metric_admin,
      emits: :draft_revised,
      rejects: [
        :current_metric_revision,
        :valid_metric_definition,
        :immutable_metric_identity,
        :permitted_metric_scope,
        :compatible_metric_revision
      ] do
      field(:expected_revision, :integer)
      field(:definition, :metric_definition)
    end

    command :activate_manual_metric, "Confirm a manual draft and its effective date",
      by: :metric_admin,
      emits: :manual_version_activated,
      rejects: [
        :current_metric_revision,
        :manual_metric_only,
        :activatable_metric_version,
        :resolved_metric_dependencies
      ] do
      field(:expected_revision, :integer)
      field(:version, :integer)
      field(:effective_date, :date)
      field(:confirmed, :boolean)
      field(:reference, :metric_reference, supplied_by: :host)
    end

    command :set_metric_enabled, "Switch visibility of the active metric independently",
      by: :metric_admin,
      emits: :enablement_changed,
      rejects: [
        :current_metric_revision,
        :activatable_metric_version,
        :resolved_metric_dependencies
      ] do
      field(:expected_revision, :integer)
      field(:enabled, :boolean)
      field(:reference, :metric_reference, supplied_by: :host)
    end

    command :restore_metric_version, "Copy an archived definition to a fresh draft",
      by: :metric_admin,
      emits: :version_restored,
      rejects: [
        :current_metric_revision,
        :restorable_metric_version,
        :permitted_metric_scope,
        :compatible_metric_revision
      ] do
      field(:expected_revision, :integer)
      field(:source_version, :integer)
    end

    event :definition_created, "Metric definition created", source: "GRO-242 v2" do
      field(:definition, :metric_definition)
      field(:version, :integer)
      field(:revision, :integer)
      field(:active_version, :integer, optional: true)
      field(:effective_date, :date, optional: true)
      field(:enabled, :boolean)
    end

    event :draft_revised, "New metric draft saved", source: "GRO-242 v2" do
      field(:definition, :metric_definition)
      field(:version, :integer)
      field(:revision, :integer)
      field(:active_version, :integer, optional: true)
      field(:effective_date, :date, optional: true)
      field(:enabled, :boolean)
    end

    event :manual_version_activated, "Manual metric version activated", source: "GRO-242 v2" do
      field(:definition, :metric_definition)
      field(:version, :integer)
      field(:revision, :integer)
      field(:active_version, :integer)
      field(:effective_date, :date)
      field(:enabled, :boolean)
    end

    event :enablement_changed, "Metric enablement changed", source: "GRO-242 v2" do
      field(:definition, :metric_definition)
      field(:version, :integer)
      field(:revision, :integer)
      field(:active_version, :integer)
      field(:effective_date, :date)
      field(:enabled, :boolean)
    end

    event :version_restored, "Archived metric copied to a draft", source: "GRO-242 v2" do
      field(:definition, :metric_definition)
      field(:version, :integer)
      field(:revision, :integer)
      field(:active_version, :integer, optional: true)
      field(:effective_date, :date, optional: true)
      field(:enabled, :boolean)
      field(:source_version, :integer)
    end
  end

  read_model :metrics, "Latest definition and active policy per metric",
    delivery: :in_transaction,
    projects: [
      :definition_created,
      :draft_revised,
      :manual_version_activated,
      :enablement_changed,
      :version_restored
    ] do
    field(:metric_id, {:id, :metric})
    field(:definition, :metric_definition)
    field(:version, :integer)
    field(:revision, :integer)
    field(:active_version, :integer, optional: true)
    field(:effective_date, :date, optional: true)
    field(:enabled, :boolean)
  end

  read_model :metric_history, "Immutable snapshots by metric and revision",
    delivery: :in_transaction,
    projects: [
      :definition_created,
      :draft_revised,
      :manual_version_activated,
      :enablement_changed,
      :version_restored
    ] do
    field(:metric_id, {:id, :metric})
    field(:definition, :metric_definition)
    field(:version, :integer)
    field(:revision, :integer)
    field(:active_version, :integer, optional: true)
    field(:effective_date, :date, optional: true)
    field(:enabled, :boolean)
    field(:source_version, :integer, optional: true)
  end

  read_model :metric_references, "Metric identities with dependency status checked at read time",
    delivery: :in_transaction,
    projects: [
      :definition_created,
      :draft_revised,
      :manual_version_activated,
      :enablement_changed,
      :version_restored
    ] do
    field(:metric_id, {:id, :metric})
    field(:status, :metric_dependency_status)
  end

  query :list_metrics, "Page permitted definitions for a record kind within bounded page sizes",
    reads: :metrics,
    by: :member do
    param(:record_kind, :metric_record_kind)
    param(:page, :integer)
    param(:page_size, :integer)
  end

  query :find_metric, "Read one permitted metric or historical version under current grants",
    reads: :metric_history,
    by: :member,
    returns: :one do
    param(:metric_id, {:id, :metric})
    param(:version, :integer, optional: true)
  end

  query :metric_dependencies,
        "Return only blocked or clear for the requested ID, blocked if unverifiable",
        reads: :metric_references,
        by: :metric_admin,
        returns: :one do
    param(:metric_id, {:id, :metric})
  end

  scenario "a new metric starts disabled with no active version" do
    command(:define_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      key_available: true
    })

    expect(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })
  end

  scenario "a successor draft preserves the enabled table version" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:revise_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 3,
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      }
    })

    expect(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })
  end

  scenario "confirming a manual draft sets its date without enabling it" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    command(:activate_manual_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 1,
      version: 1,
      effective_date: "2026-12-01",
      confirmed: true,
      reference: :clear
    })

    expect(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })
  end

  scenario "an administrator enables the active version independently" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:set_metric_enabled, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 2,
      enabled: true,
      reference: :clear
    })

    expect(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })
  end

  scenario "restoring archived version one leaves version two active" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 5,
      enabled: true,
      active_version: 2,
      effective_date: "2026-12-14"
    })

    command(:restore_metric_version, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 5,
      source_version: 1
    })

    expect(:version_restored, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 3,
      revision: 6,
      enabled: true,
      source_version: 1,
      active_version: 2,
      effective_date: "2026-12-14"
    })
  end

  scenario "another metric already owns the bookings key" do
    command(:define_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      key_available: false
    })

    rejected(:unique_metric_key)
  end

  scenario "percentages cannot be summed as booking amounts" do
    command(:define_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :percent,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      key_available: true
    })

    rejected(:valid_metric_definition)
  end

  scenario "a draft revision cannot rename the stable key" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    command(:revise_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 1,
      definition: %{
        key: "orders",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      }
    })

    rejected(:immutable_metric_identity)
  end

  scenario "activation advanced the revision before this edit" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:revise_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 1,
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      }
    })

    rejected(:current_metric_revision)
  end

  scenario "an unmapped audience cannot grant workspace access" do
    command(:define_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "everyone"
      },
      key_available: true
    })

    rejected(:permitted_metric_scope)
  end

  scenario "an enabled money definition cannot change to a count" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:revise_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 3,
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :number,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      }
    })

    rejected(:compatible_metric_revision)
  end

  scenario "confirmation cannot activate a formula draft" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :formula,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    command(:activate_manual_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 1,
      version: 1,
      effective_date: "2026-12-01",
      confirmed: true,
      reference: :clear
    })

    rejected(:manual_metric_only)
  end

  scenario "a draft cannot be enabled before activation" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    command(:set_metric_enabled, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 1,
      enabled: true,
      reference: :clear
    })

    rejected(:activatable_metric_version)
  end

  scenario "a shared Companies column blocks activation without table support" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:activate_manual_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 4,
      version: 2,
      effective_date: "2026-12-14",
      confirmed: true,
      reference: :referenced
    })

    rejected(:resolved_metric_dependencies)
  end

  scenario "the active definition is not an archived version" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:restore_metric_version, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 3,
      source_version: 1
    })

    rejected(:restorable_metric_version)
  end

  scenario "after author repair the successor can drop table support" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:activate_manual_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 4,
      version: 2,
      effective_date: "2026-12-14",
      confirmed: true,
      reference: :clear
    })

    expect(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 5,
      enabled: true,
      active_version: 2,
      effective_date: "2026-12-14"
    })
  end

  scenario "a compatible successor retains the referenced column" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Confirmed bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:activate_manual_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 4,
      version: 2,
      effective_date: "2026-12-14",
      confirmed: true,
      reference: :referenced
    })

    expect(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Confirmed bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 5,
      enabled: true,
      active_version: 2,
      effective_date: "2026-12-14"
    })
  end

  scenario "an unreadable source cannot prove activation safe" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:activate_manual_metric, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 4,
      version: 2,
      effective_date: "2026-12-14",
      confirmed: true,
      reference: :unverifiable
    })

    rejected(:resolved_metric_dependencies)
  end

  scenario "disable immediately despite the reference and pending draft" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:set_metric_enabled, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 4,
      enabled: false,
      reference: :referenced
    })

    expect(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 5,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })
  end

  scenario "an unreadable source cannot delay disabling" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:set_metric_enabled, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 3,
      enabled: false,
      reference: :unverifiable
    })

    expect(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 4,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })
  end

  scenario "re-enabling checks the active version despite a newer draft" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:draft_revised, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 2,
      revision: 4,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 5,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    command(:set_metric_enabled, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      expected_revision: 5,
      enabled: true,
      reference: :unverifiable
    })

    rejected(:resolved_metric_dependencies)
  end

  scenario "without a credential the catalogue hides even enabled metrics" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    query(:list_metrics, %{record_kind: :company, page: 1, page_size: 25})
    answers([])
  end

  scenario "a known version still requires read grants" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    given(:manual_version_activated, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 2,
      enabled: false,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    given(:enablement_changed, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 3,
      enabled: true,
      active_version: 1,
      effective_date: "2026-12-01"
    })

    query(:find_metric, %{metric_id: "268da95d-6536-47de-b596-989a9a59154f", version: 1})
    answers(nil)
  end

  scenario "dependency status requires its administrator capability" do
    given(:definition_created, %{
      metric_id: "268da95d-6536-47de-b596-989a9a59154f",
      definition: %{
        key: "bookings",
        name: "Bookings",
        abbreviation: "BKG",
        meaning: "Value of confirmed bookings",
        record_kind: :company,
        output_type: :money,
        aggregation: "sum",
        surfaces: ["table", "detail"],
        mode: :manual,
        read_scope: "explicit_grants"
      },
      version: 1,
      revision: 1,
      enabled: false
    })

    query(:metric_dependencies, %{metric_id: "268da95d-6536-47de-b596-989a9a59154f"})
    answers(nil)
  end
end
