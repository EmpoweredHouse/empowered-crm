defmodule Crm.Contracts.Industries do
  @moduledoc """
  One directory tree per installation starts empty at version zero. Each accepted
  change advances the version by one. Only an industry administrator with the
  individual command grant may change it. The separate query grant permits a
  member or industry administrator to read the tree, including archived entries.
  Preview archive impact from that authorized version. Neither role gains access
  to companies or saved views here.

  The host assigns a stable ID on addition. A missing parent denotes a root.
  Keep every ID and parent edge on archive. Record the target and all its active
  descendants as affected IDs. Restore only the named industry. Its children
  remain archived until restored separately. Replay the recorded changes in
  version order, using the affected IDs recorded at archive time.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.industries"

  aggregate :industry_tree, "Directory industry tree" do
    identity(:tree_id)

    state do
      field(:version, :integer, default: 0)
      field(:industries, {:list, :industry_node}, default: [])
    end

    invariant(:canonical_industry_tree, "Only the tree ID directory is valid")
    invariant(:current_tree_version, "The expected version must match the current tree version")
    invariant(:valid_industry_name, "A trimmed industry name has 1 to 100 characters")

    invariant(
      :unique_sibling_name,
      "Siblings including archived entries have distinct normalized names after trimming and case normalization"
    )

    invariant(
      :active_industry,
      "Only an existing active industry can be renamed, moved or archived"
    )

    invariant(
      :active_industry_parent,
      "An industry at any level below the root needs an existing active parent"
    )

    invariant(
      :acyclic_industry_tree,
      "An industry cannot move under itself or one of its descendants"
    )

    invariant(
      :bounded_industry_depth,
      "Counting roots as level one, the entire subtree including archived entries must fit within eight levels"
    )

    invariant(
      :bounded_industry_count,
      "The tree retains at most 1,000 industries including archived entries"
    )

    invariant(:archived_industry, "Only an existing archived industry can be restored")

    command :add_industry, "Add an industry",
      by: :industry_administrator,
      emits: :industry_added,
      rejects: [
        :canonical_industry_tree,
        :current_tree_version,
        :valid_industry_name,
        :active_industry_parent,
        :unique_sibling_name,
        :bounded_industry_depth,
        :bounded_industry_count
      ] do
      field(:expected_version, :integer)
      field(:industry_id, :id, supplied_by: :host)
      field(:name, :string)
      field(:parent_id, :id, optional: true)
    end

    command :rename_industry, "Rename an active industry",
      by: :industry_administrator,
      emits: :industry_renamed,
      rejects: [
        :canonical_industry_tree,
        :current_tree_version,
        :active_industry,
        :valid_industry_name,
        :unique_sibling_name
      ] do
      field(:expected_version, :integer)
      field(:industry_id, :id)
      field(:name, :string)
    end

    command :move_industry, "Move an industry and its descendants",
      by: :industry_administrator,
      emits: :industry_moved,
      rejects: [
        :canonical_industry_tree,
        :current_tree_version,
        :active_industry,
        :active_industry_parent,
        :acyclic_industry_tree,
        :unique_sibling_name,
        :bounded_industry_depth
      ] do
      field(:expected_version, :integer)
      field(:industry_id, :id)
      field(:parent_id, :id, optional: true)
    end

    command :archive_industry, "Archive an industry and its active descendants",
      by: :industry_administrator,
      emits: :industry_archived,
      rejects: [:canonical_industry_tree, :current_tree_version, :active_industry] do
      field(:expected_version, :integer)
      field(:industry_id, :id)
    end

    command :restore_industry, "Restore one archived industry",
      by: :industry_administrator,
      emits: :industry_restored,
      rejects: [
        :canonical_industry_tree,
        :current_tree_version,
        :archived_industry,
        :active_industry_parent
      ] do
      field(:expected_version, :integer)
      field(:industry_id, :id)
    end

    event :industry_added, "Industry added", source: "GRO-239 v1" do
      field(:industry_id, :id)
      field(:version, :integer)
      field(:name, :string)
      field(:parent_id, :id, optional: true)
    end

    event :industry_renamed, "Industry renamed", source: "GRO-239 v1" do
      field(:industry_id, :id)
      field(:version, :integer)
      field(:name, :string)
    end

    event :industry_moved, "Industry moved", source: "GRO-239 v1" do
      field(:industry_id, :id)
      field(:version, :integer)
      field(:parent_id, :id, optional: true)
    end

    event :industry_archived, "Industry subtree archived", source: "GRO-239 v1" do
      field(:industry_id, :id)
      field(:version, :integer)
      field(:affected_ids, {:list, :id})
    end

    event :industry_restored, "Industry restored individually", source: "GRO-239 v1" do
      field(:industry_id, :id)
      field(:version, :integer)
    end
  end

  read_model :industry_directory, "Current industry tree including archived entries",
    delivery: :in_transaction,
    projects: [
      :industry_added,
      :industry_renamed,
      :industry_moved,
      :industry_archived,
      :industry_restored
    ] do
    field(:tree_id, {:id, :industry_tree})
    field(:version, :integer)
    field(:industries, {:list, :industry_node})
  end

  query(:get_industry_tree, "Read the directory tree and its current version",
    reads: :industry_directory,
    by: [:member, :industry_administrator],
    returns: :one
  )

  scenario "the empty directory has version zero before the first addition" do
    query(:get_industry_tree)
    answers(%{tree_id: "directory", version: 0, industries: []})
  end

  scenario "the first industry starts the directory at version one",
    actor: :industry_administrator do
    command(:add_industry, %{
      tree_id: "directory",
      expected_version: 0,
      industry_id: "mfg",
      name: "Manufacturing"
    })

    expect(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })
  end

  scenario "an administrator adds Pharmaceutical below Manufacturing",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    command(:add_industry, %{
      tree_id: "directory",
      expected_version: 1,
      industry_id: "pharma",
      name: " Pharmaceutical ",
      parent_id: "mfg"
    })

    expect(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })
  end

  scenario "a new name retains the pharmaceutical industry ID", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    command(:rename_industry, %{
      tree_id: "directory",
      expected_version: 2,
      industry_id: "pharma",
      name: "Medicines"
    })

    expect(:industry_renamed, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 3,
      name: "Medicines"
    })
  end

  scenario "moving Pharmaceutical to the root retains its ID and descendants",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    command(:move_industry, %{tree_id: "directory", expected_version: 3, industry_id: "pharma"})

    expect(:industry_moved, %{tree_id: "directory", industry_id: "pharma", version: 4})
  end

  scenario "archiving Pharmaceutical includes its child and leaves Manufacturing active",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    command(:archive_industry, %{tree_id: "directory", expected_version: 3, industry_id: "pharma"})

    expect(:industry_archived, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 4,
      affected_ids: ["pharma", "generics"]
    })
  end

  scenario "restoring Pharmaceutical leaves Generic medicines archived",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    given(:industry_archived, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 4,
      affected_ids: ["pharma", "generics"]
    })

    command(:restore_industry, %{tree_id: "directory", expected_version: 4, industry_id: "pharma"})

    expect(:industry_restored, %{tree_id: "directory", industry_id: "pharma", version: 5})
  end

  scenario "another tree ID cannot start a second directory", actor: :industry_administrator do
    command(:add_industry, %{
      tree_id: "other",
      expected_version: 0,
      industry_id: "mfg",
      name: "Manufacturing"
    })

    rejected(:canonical_industry_tree)
  end

  scenario "a stale rename cannot overwrite a newer tree", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    command(:rename_industry, %{
      tree_id: "directory",
      expected_version: 1,
      industry_id: "mfg",
      name: "Production"
    })

    rejected(:current_tree_version)
  end

  scenario "spaces alone leave no industry name", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    command(:rename_industry, %{
      tree_id: "directory",
      expected_version: 1,
      industry_id: "mfg",
      name: "   "
    })

    rejected(:valid_industry_name)
  end

  scenario "an archived sibling reserves its normalized name", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    given(:industry_archived, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 4,
      affected_ids: ["pharma", "generics"]
    })

    command(:add_industry, %{
      tree_id: "directory",
      expected_version: 4,
      industry_id: "new",
      name: " PHARMACEUTICAL ",
      parent_id: "mfg"
    })

    rejected(:unique_sibling_name)
  end

  scenario "an archived industry cannot be renamed", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    given(:industry_archived, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 4,
      affected_ids: ["pharma", "generics"]
    })

    command(:rename_industry, %{
      tree_id: "directory",
      expected_version: 4,
      industry_id: "pharma",
      name: "Medicines"
    })

    rejected(:active_industry)
  end

  scenario "a child cannot return before its archived parent", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    given(:industry_archived, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 4,
      affected_ids: ["pharma", "generics"]
    })

    command(:restore_industry, %{
      tree_id: "directory",
      expected_version: 4,
      industry_id: "generics"
    })

    rejected(:active_industry_parent)
  end

  scenario "Manufacturing cannot move below its grandchild", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "pharma",
      version: 2,
      name: "Pharmaceutical",
      parent_id: "mfg"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "generics",
      version: 3,
      name: "Generic medicines",
      parent_id: "pharma"
    })

    command(:move_industry, %{
      tree_id: "directory",
      expected_version: 3,
      industry_id: "mfg",
      parent_id: "generics"
    })

    rejected(:acyclic_industry_tree)
  end

  scenario "a move to level eight cannot push a child to level nine",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s1",
      version: 1,
      name: "Services"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s2",
      version: 2,
      name: "Transport",
      parent_id: "s1"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s3",
      version: 3,
      name: "Freight",
      parent_id: "s2"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s4",
      version: 4,
      name: "Road freight",
      parent_id: "s3"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s5",
      version: 5,
      name: "Specialized freight",
      parent_id: "s4"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s6",
      version: 6,
      name: "Cold chain",
      parent_id: "s5"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "s7",
      version: 7,
      name: "Refrigerated freight",
      parent_id: "s6"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "medical",
      version: 8,
      name: "Medical logistics"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "vaccines",
      version: 9,
      name: "Vaccine logistics",
      parent_id: "medical"
    })

    command(:move_industry, %{
      tree_id: "directory",
      expected_version: 9,
      industry_id: "medical",
      parent_id: "s7"
    })

    rejected(:bounded_industry_depth)
  end

  scenario "an active industry cannot be restored", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    command(:restore_industry, %{tree_id: "directory", expected_version: 1, industry_id: "mfg"})

    rejected(:archived_industry)
  end

  scenario "a missing parent cannot receive a new industry", actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    command(:add_industry, %{
      tree_id: "directory",
      expected_version: 1,
      industry_id: "new",
      name: "Medicines",
      parent_id: "unknown"
    })

    rejected(:active_industry_parent)
  end

  scenario "a name longer than one hundred characters is refused",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "mfg",
      version: 1,
      name: "Manufacturing"
    })

    command(:rename_industry, %{
      tree_id: "directory",
      expected_version: 1,
      industry_id: "mfg",
      name:
        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    })

    rejected(:valid_industry_name)
  end

  scenario "one archived and 999 active industries fill the directory",
    actor: :industry_administrator do
    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i1",
      version: 1,
      name: "Sector 1"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i2",
      version: 2,
      name: "Sector 2"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i3",
      version: 3,
      name: "Sector 3"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i4",
      version: 4,
      name: "Sector 4"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i5",
      version: 5,
      name: "Sector 5"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i6",
      version: 6,
      name: "Sector 6"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i7",
      version: 7,
      name: "Sector 7"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i8",
      version: 8,
      name: "Sector 8"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i9",
      version: 9,
      name: "Sector 9"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i10",
      version: 10,
      name: "Sector 10"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i11",
      version: 11,
      name: "Sector 11"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i12",
      version: 12,
      name: "Sector 12"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i13",
      version: 13,
      name: "Sector 13"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i14",
      version: 14,
      name: "Sector 14"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i15",
      version: 15,
      name: "Sector 15"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i16",
      version: 16,
      name: "Sector 16"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i17",
      version: 17,
      name: "Sector 17"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i18",
      version: 18,
      name: "Sector 18"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i19",
      version: 19,
      name: "Sector 19"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i20",
      version: 20,
      name: "Sector 20"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i21",
      version: 21,
      name: "Sector 21"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i22",
      version: 22,
      name: "Sector 22"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i23",
      version: 23,
      name: "Sector 23"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i24",
      version: 24,
      name: "Sector 24"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i25",
      version: 25,
      name: "Sector 25"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i26",
      version: 26,
      name: "Sector 26"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i27",
      version: 27,
      name: "Sector 27"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i28",
      version: 28,
      name: "Sector 28"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i29",
      version: 29,
      name: "Sector 29"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i30",
      version: 30,
      name: "Sector 30"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i31",
      version: 31,
      name: "Sector 31"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i32",
      version: 32,
      name: "Sector 32"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i33",
      version: 33,
      name: "Sector 33"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i34",
      version: 34,
      name: "Sector 34"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i35",
      version: 35,
      name: "Sector 35"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i36",
      version: 36,
      name: "Sector 36"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i37",
      version: 37,
      name: "Sector 37"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i38",
      version: 38,
      name: "Sector 38"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i39",
      version: 39,
      name: "Sector 39"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i40",
      version: 40,
      name: "Sector 40"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i41",
      version: 41,
      name: "Sector 41"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i42",
      version: 42,
      name: "Sector 42"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i43",
      version: 43,
      name: "Sector 43"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i44",
      version: 44,
      name: "Sector 44"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i45",
      version: 45,
      name: "Sector 45"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i46",
      version: 46,
      name: "Sector 46"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i47",
      version: 47,
      name: "Sector 47"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i48",
      version: 48,
      name: "Sector 48"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i49",
      version: 49,
      name: "Sector 49"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i50",
      version: 50,
      name: "Sector 50"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i51",
      version: 51,
      name: "Sector 51"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i52",
      version: 52,
      name: "Sector 52"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i53",
      version: 53,
      name: "Sector 53"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i54",
      version: 54,
      name: "Sector 54"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i55",
      version: 55,
      name: "Sector 55"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i56",
      version: 56,
      name: "Sector 56"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i57",
      version: 57,
      name: "Sector 57"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i58",
      version: 58,
      name: "Sector 58"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i59",
      version: 59,
      name: "Sector 59"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i60",
      version: 60,
      name: "Sector 60"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i61",
      version: 61,
      name: "Sector 61"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i62",
      version: 62,
      name: "Sector 62"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i63",
      version: 63,
      name: "Sector 63"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i64",
      version: 64,
      name: "Sector 64"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i65",
      version: 65,
      name: "Sector 65"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i66",
      version: 66,
      name: "Sector 66"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i67",
      version: 67,
      name: "Sector 67"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i68",
      version: 68,
      name: "Sector 68"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i69",
      version: 69,
      name: "Sector 69"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i70",
      version: 70,
      name: "Sector 70"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i71",
      version: 71,
      name: "Sector 71"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i72",
      version: 72,
      name: "Sector 72"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i73",
      version: 73,
      name: "Sector 73"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i74",
      version: 74,
      name: "Sector 74"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i75",
      version: 75,
      name: "Sector 75"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i76",
      version: 76,
      name: "Sector 76"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i77",
      version: 77,
      name: "Sector 77"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i78",
      version: 78,
      name: "Sector 78"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i79",
      version: 79,
      name: "Sector 79"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i80",
      version: 80,
      name: "Sector 80"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i81",
      version: 81,
      name: "Sector 81"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i82",
      version: 82,
      name: "Sector 82"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i83",
      version: 83,
      name: "Sector 83"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i84",
      version: 84,
      name: "Sector 84"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i85",
      version: 85,
      name: "Sector 85"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i86",
      version: 86,
      name: "Sector 86"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i87",
      version: 87,
      name: "Sector 87"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i88",
      version: 88,
      name: "Sector 88"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i89",
      version: 89,
      name: "Sector 89"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i90",
      version: 90,
      name: "Sector 90"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i91",
      version: 91,
      name: "Sector 91"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i92",
      version: 92,
      name: "Sector 92"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i93",
      version: 93,
      name: "Sector 93"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i94",
      version: 94,
      name: "Sector 94"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i95",
      version: 95,
      name: "Sector 95"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i96",
      version: 96,
      name: "Sector 96"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i97",
      version: 97,
      name: "Sector 97"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i98",
      version: 98,
      name: "Sector 98"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i99",
      version: 99,
      name: "Sector 99"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i100",
      version: 100,
      name: "Sector 100"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i101",
      version: 101,
      name: "Sector 101"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i102",
      version: 102,
      name: "Sector 102"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i103",
      version: 103,
      name: "Sector 103"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i104",
      version: 104,
      name: "Sector 104"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i105",
      version: 105,
      name: "Sector 105"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i106",
      version: 106,
      name: "Sector 106"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i107",
      version: 107,
      name: "Sector 107"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i108",
      version: 108,
      name: "Sector 108"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i109",
      version: 109,
      name: "Sector 109"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i110",
      version: 110,
      name: "Sector 110"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i111",
      version: 111,
      name: "Sector 111"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i112",
      version: 112,
      name: "Sector 112"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i113",
      version: 113,
      name: "Sector 113"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i114",
      version: 114,
      name: "Sector 114"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i115",
      version: 115,
      name: "Sector 115"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i116",
      version: 116,
      name: "Sector 116"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i117",
      version: 117,
      name: "Sector 117"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i118",
      version: 118,
      name: "Sector 118"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i119",
      version: 119,
      name: "Sector 119"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i120",
      version: 120,
      name: "Sector 120"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i121",
      version: 121,
      name: "Sector 121"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i122",
      version: 122,
      name: "Sector 122"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i123",
      version: 123,
      name: "Sector 123"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i124",
      version: 124,
      name: "Sector 124"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i125",
      version: 125,
      name: "Sector 125"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i126",
      version: 126,
      name: "Sector 126"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i127",
      version: 127,
      name: "Sector 127"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i128",
      version: 128,
      name: "Sector 128"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i129",
      version: 129,
      name: "Sector 129"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i130",
      version: 130,
      name: "Sector 130"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i131",
      version: 131,
      name: "Sector 131"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i132",
      version: 132,
      name: "Sector 132"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i133",
      version: 133,
      name: "Sector 133"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i134",
      version: 134,
      name: "Sector 134"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i135",
      version: 135,
      name: "Sector 135"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i136",
      version: 136,
      name: "Sector 136"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i137",
      version: 137,
      name: "Sector 137"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i138",
      version: 138,
      name: "Sector 138"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i139",
      version: 139,
      name: "Sector 139"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i140",
      version: 140,
      name: "Sector 140"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i141",
      version: 141,
      name: "Sector 141"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i142",
      version: 142,
      name: "Sector 142"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i143",
      version: 143,
      name: "Sector 143"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i144",
      version: 144,
      name: "Sector 144"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i145",
      version: 145,
      name: "Sector 145"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i146",
      version: 146,
      name: "Sector 146"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i147",
      version: 147,
      name: "Sector 147"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i148",
      version: 148,
      name: "Sector 148"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i149",
      version: 149,
      name: "Sector 149"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i150",
      version: 150,
      name: "Sector 150"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i151",
      version: 151,
      name: "Sector 151"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i152",
      version: 152,
      name: "Sector 152"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i153",
      version: 153,
      name: "Sector 153"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i154",
      version: 154,
      name: "Sector 154"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i155",
      version: 155,
      name: "Sector 155"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i156",
      version: 156,
      name: "Sector 156"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i157",
      version: 157,
      name: "Sector 157"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i158",
      version: 158,
      name: "Sector 158"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i159",
      version: 159,
      name: "Sector 159"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i160",
      version: 160,
      name: "Sector 160"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i161",
      version: 161,
      name: "Sector 161"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i162",
      version: 162,
      name: "Sector 162"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i163",
      version: 163,
      name: "Sector 163"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i164",
      version: 164,
      name: "Sector 164"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i165",
      version: 165,
      name: "Sector 165"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i166",
      version: 166,
      name: "Sector 166"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i167",
      version: 167,
      name: "Sector 167"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i168",
      version: 168,
      name: "Sector 168"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i169",
      version: 169,
      name: "Sector 169"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i170",
      version: 170,
      name: "Sector 170"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i171",
      version: 171,
      name: "Sector 171"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i172",
      version: 172,
      name: "Sector 172"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i173",
      version: 173,
      name: "Sector 173"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i174",
      version: 174,
      name: "Sector 174"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i175",
      version: 175,
      name: "Sector 175"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i176",
      version: 176,
      name: "Sector 176"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i177",
      version: 177,
      name: "Sector 177"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i178",
      version: 178,
      name: "Sector 178"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i179",
      version: 179,
      name: "Sector 179"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i180",
      version: 180,
      name: "Sector 180"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i181",
      version: 181,
      name: "Sector 181"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i182",
      version: 182,
      name: "Sector 182"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i183",
      version: 183,
      name: "Sector 183"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i184",
      version: 184,
      name: "Sector 184"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i185",
      version: 185,
      name: "Sector 185"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i186",
      version: 186,
      name: "Sector 186"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i187",
      version: 187,
      name: "Sector 187"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i188",
      version: 188,
      name: "Sector 188"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i189",
      version: 189,
      name: "Sector 189"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i190",
      version: 190,
      name: "Sector 190"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i191",
      version: 191,
      name: "Sector 191"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i192",
      version: 192,
      name: "Sector 192"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i193",
      version: 193,
      name: "Sector 193"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i194",
      version: 194,
      name: "Sector 194"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i195",
      version: 195,
      name: "Sector 195"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i196",
      version: 196,
      name: "Sector 196"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i197",
      version: 197,
      name: "Sector 197"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i198",
      version: 198,
      name: "Sector 198"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i199",
      version: 199,
      name: "Sector 199"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i200",
      version: 200,
      name: "Sector 200"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i201",
      version: 201,
      name: "Sector 201"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i202",
      version: 202,
      name: "Sector 202"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i203",
      version: 203,
      name: "Sector 203"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i204",
      version: 204,
      name: "Sector 204"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i205",
      version: 205,
      name: "Sector 205"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i206",
      version: 206,
      name: "Sector 206"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i207",
      version: 207,
      name: "Sector 207"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i208",
      version: 208,
      name: "Sector 208"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i209",
      version: 209,
      name: "Sector 209"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i210",
      version: 210,
      name: "Sector 210"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i211",
      version: 211,
      name: "Sector 211"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i212",
      version: 212,
      name: "Sector 212"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i213",
      version: 213,
      name: "Sector 213"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i214",
      version: 214,
      name: "Sector 214"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i215",
      version: 215,
      name: "Sector 215"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i216",
      version: 216,
      name: "Sector 216"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i217",
      version: 217,
      name: "Sector 217"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i218",
      version: 218,
      name: "Sector 218"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i219",
      version: 219,
      name: "Sector 219"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i220",
      version: 220,
      name: "Sector 220"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i221",
      version: 221,
      name: "Sector 221"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i222",
      version: 222,
      name: "Sector 222"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i223",
      version: 223,
      name: "Sector 223"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i224",
      version: 224,
      name: "Sector 224"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i225",
      version: 225,
      name: "Sector 225"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i226",
      version: 226,
      name: "Sector 226"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i227",
      version: 227,
      name: "Sector 227"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i228",
      version: 228,
      name: "Sector 228"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i229",
      version: 229,
      name: "Sector 229"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i230",
      version: 230,
      name: "Sector 230"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i231",
      version: 231,
      name: "Sector 231"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i232",
      version: 232,
      name: "Sector 232"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i233",
      version: 233,
      name: "Sector 233"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i234",
      version: 234,
      name: "Sector 234"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i235",
      version: 235,
      name: "Sector 235"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i236",
      version: 236,
      name: "Sector 236"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i237",
      version: 237,
      name: "Sector 237"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i238",
      version: 238,
      name: "Sector 238"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i239",
      version: 239,
      name: "Sector 239"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i240",
      version: 240,
      name: "Sector 240"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i241",
      version: 241,
      name: "Sector 241"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i242",
      version: 242,
      name: "Sector 242"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i243",
      version: 243,
      name: "Sector 243"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i244",
      version: 244,
      name: "Sector 244"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i245",
      version: 245,
      name: "Sector 245"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i246",
      version: 246,
      name: "Sector 246"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i247",
      version: 247,
      name: "Sector 247"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i248",
      version: 248,
      name: "Sector 248"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i249",
      version: 249,
      name: "Sector 249"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i250",
      version: 250,
      name: "Sector 250"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i251",
      version: 251,
      name: "Sector 251"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i252",
      version: 252,
      name: "Sector 252"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i253",
      version: 253,
      name: "Sector 253"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i254",
      version: 254,
      name: "Sector 254"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i255",
      version: 255,
      name: "Sector 255"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i256",
      version: 256,
      name: "Sector 256"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i257",
      version: 257,
      name: "Sector 257"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i258",
      version: 258,
      name: "Sector 258"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i259",
      version: 259,
      name: "Sector 259"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i260",
      version: 260,
      name: "Sector 260"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i261",
      version: 261,
      name: "Sector 261"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i262",
      version: 262,
      name: "Sector 262"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i263",
      version: 263,
      name: "Sector 263"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i264",
      version: 264,
      name: "Sector 264"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i265",
      version: 265,
      name: "Sector 265"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i266",
      version: 266,
      name: "Sector 266"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i267",
      version: 267,
      name: "Sector 267"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i268",
      version: 268,
      name: "Sector 268"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i269",
      version: 269,
      name: "Sector 269"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i270",
      version: 270,
      name: "Sector 270"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i271",
      version: 271,
      name: "Sector 271"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i272",
      version: 272,
      name: "Sector 272"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i273",
      version: 273,
      name: "Sector 273"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i274",
      version: 274,
      name: "Sector 274"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i275",
      version: 275,
      name: "Sector 275"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i276",
      version: 276,
      name: "Sector 276"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i277",
      version: 277,
      name: "Sector 277"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i278",
      version: 278,
      name: "Sector 278"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i279",
      version: 279,
      name: "Sector 279"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i280",
      version: 280,
      name: "Sector 280"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i281",
      version: 281,
      name: "Sector 281"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i282",
      version: 282,
      name: "Sector 282"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i283",
      version: 283,
      name: "Sector 283"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i284",
      version: 284,
      name: "Sector 284"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i285",
      version: 285,
      name: "Sector 285"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i286",
      version: 286,
      name: "Sector 286"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i287",
      version: 287,
      name: "Sector 287"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i288",
      version: 288,
      name: "Sector 288"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i289",
      version: 289,
      name: "Sector 289"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i290",
      version: 290,
      name: "Sector 290"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i291",
      version: 291,
      name: "Sector 291"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i292",
      version: 292,
      name: "Sector 292"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i293",
      version: 293,
      name: "Sector 293"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i294",
      version: 294,
      name: "Sector 294"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i295",
      version: 295,
      name: "Sector 295"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i296",
      version: 296,
      name: "Sector 296"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i297",
      version: 297,
      name: "Sector 297"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i298",
      version: 298,
      name: "Sector 298"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i299",
      version: 299,
      name: "Sector 299"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i300",
      version: 300,
      name: "Sector 300"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i301",
      version: 301,
      name: "Sector 301"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i302",
      version: 302,
      name: "Sector 302"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i303",
      version: 303,
      name: "Sector 303"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i304",
      version: 304,
      name: "Sector 304"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i305",
      version: 305,
      name: "Sector 305"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i306",
      version: 306,
      name: "Sector 306"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i307",
      version: 307,
      name: "Sector 307"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i308",
      version: 308,
      name: "Sector 308"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i309",
      version: 309,
      name: "Sector 309"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i310",
      version: 310,
      name: "Sector 310"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i311",
      version: 311,
      name: "Sector 311"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i312",
      version: 312,
      name: "Sector 312"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i313",
      version: 313,
      name: "Sector 313"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i314",
      version: 314,
      name: "Sector 314"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i315",
      version: 315,
      name: "Sector 315"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i316",
      version: 316,
      name: "Sector 316"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i317",
      version: 317,
      name: "Sector 317"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i318",
      version: 318,
      name: "Sector 318"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i319",
      version: 319,
      name: "Sector 319"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i320",
      version: 320,
      name: "Sector 320"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i321",
      version: 321,
      name: "Sector 321"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i322",
      version: 322,
      name: "Sector 322"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i323",
      version: 323,
      name: "Sector 323"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i324",
      version: 324,
      name: "Sector 324"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i325",
      version: 325,
      name: "Sector 325"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i326",
      version: 326,
      name: "Sector 326"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i327",
      version: 327,
      name: "Sector 327"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i328",
      version: 328,
      name: "Sector 328"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i329",
      version: 329,
      name: "Sector 329"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i330",
      version: 330,
      name: "Sector 330"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i331",
      version: 331,
      name: "Sector 331"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i332",
      version: 332,
      name: "Sector 332"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i333",
      version: 333,
      name: "Sector 333"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i334",
      version: 334,
      name: "Sector 334"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i335",
      version: 335,
      name: "Sector 335"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i336",
      version: 336,
      name: "Sector 336"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i337",
      version: 337,
      name: "Sector 337"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i338",
      version: 338,
      name: "Sector 338"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i339",
      version: 339,
      name: "Sector 339"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i340",
      version: 340,
      name: "Sector 340"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i341",
      version: 341,
      name: "Sector 341"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i342",
      version: 342,
      name: "Sector 342"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i343",
      version: 343,
      name: "Sector 343"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i344",
      version: 344,
      name: "Sector 344"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i345",
      version: 345,
      name: "Sector 345"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i346",
      version: 346,
      name: "Sector 346"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i347",
      version: 347,
      name: "Sector 347"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i348",
      version: 348,
      name: "Sector 348"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i349",
      version: 349,
      name: "Sector 349"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i350",
      version: 350,
      name: "Sector 350"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i351",
      version: 351,
      name: "Sector 351"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i352",
      version: 352,
      name: "Sector 352"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i353",
      version: 353,
      name: "Sector 353"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i354",
      version: 354,
      name: "Sector 354"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i355",
      version: 355,
      name: "Sector 355"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i356",
      version: 356,
      name: "Sector 356"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i357",
      version: 357,
      name: "Sector 357"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i358",
      version: 358,
      name: "Sector 358"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i359",
      version: 359,
      name: "Sector 359"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i360",
      version: 360,
      name: "Sector 360"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i361",
      version: 361,
      name: "Sector 361"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i362",
      version: 362,
      name: "Sector 362"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i363",
      version: 363,
      name: "Sector 363"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i364",
      version: 364,
      name: "Sector 364"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i365",
      version: 365,
      name: "Sector 365"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i366",
      version: 366,
      name: "Sector 366"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i367",
      version: 367,
      name: "Sector 367"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i368",
      version: 368,
      name: "Sector 368"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i369",
      version: 369,
      name: "Sector 369"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i370",
      version: 370,
      name: "Sector 370"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i371",
      version: 371,
      name: "Sector 371"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i372",
      version: 372,
      name: "Sector 372"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i373",
      version: 373,
      name: "Sector 373"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i374",
      version: 374,
      name: "Sector 374"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i375",
      version: 375,
      name: "Sector 375"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i376",
      version: 376,
      name: "Sector 376"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i377",
      version: 377,
      name: "Sector 377"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i378",
      version: 378,
      name: "Sector 378"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i379",
      version: 379,
      name: "Sector 379"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i380",
      version: 380,
      name: "Sector 380"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i381",
      version: 381,
      name: "Sector 381"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i382",
      version: 382,
      name: "Sector 382"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i383",
      version: 383,
      name: "Sector 383"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i384",
      version: 384,
      name: "Sector 384"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i385",
      version: 385,
      name: "Sector 385"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i386",
      version: 386,
      name: "Sector 386"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i387",
      version: 387,
      name: "Sector 387"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i388",
      version: 388,
      name: "Sector 388"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i389",
      version: 389,
      name: "Sector 389"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i390",
      version: 390,
      name: "Sector 390"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i391",
      version: 391,
      name: "Sector 391"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i392",
      version: 392,
      name: "Sector 392"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i393",
      version: 393,
      name: "Sector 393"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i394",
      version: 394,
      name: "Sector 394"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i395",
      version: 395,
      name: "Sector 395"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i396",
      version: 396,
      name: "Sector 396"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i397",
      version: 397,
      name: "Sector 397"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i398",
      version: 398,
      name: "Sector 398"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i399",
      version: 399,
      name: "Sector 399"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i400",
      version: 400,
      name: "Sector 400"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i401",
      version: 401,
      name: "Sector 401"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i402",
      version: 402,
      name: "Sector 402"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i403",
      version: 403,
      name: "Sector 403"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i404",
      version: 404,
      name: "Sector 404"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i405",
      version: 405,
      name: "Sector 405"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i406",
      version: 406,
      name: "Sector 406"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i407",
      version: 407,
      name: "Sector 407"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i408",
      version: 408,
      name: "Sector 408"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i409",
      version: 409,
      name: "Sector 409"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i410",
      version: 410,
      name: "Sector 410"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i411",
      version: 411,
      name: "Sector 411"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i412",
      version: 412,
      name: "Sector 412"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i413",
      version: 413,
      name: "Sector 413"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i414",
      version: 414,
      name: "Sector 414"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i415",
      version: 415,
      name: "Sector 415"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i416",
      version: 416,
      name: "Sector 416"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i417",
      version: 417,
      name: "Sector 417"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i418",
      version: 418,
      name: "Sector 418"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i419",
      version: 419,
      name: "Sector 419"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i420",
      version: 420,
      name: "Sector 420"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i421",
      version: 421,
      name: "Sector 421"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i422",
      version: 422,
      name: "Sector 422"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i423",
      version: 423,
      name: "Sector 423"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i424",
      version: 424,
      name: "Sector 424"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i425",
      version: 425,
      name: "Sector 425"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i426",
      version: 426,
      name: "Sector 426"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i427",
      version: 427,
      name: "Sector 427"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i428",
      version: 428,
      name: "Sector 428"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i429",
      version: 429,
      name: "Sector 429"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i430",
      version: 430,
      name: "Sector 430"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i431",
      version: 431,
      name: "Sector 431"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i432",
      version: 432,
      name: "Sector 432"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i433",
      version: 433,
      name: "Sector 433"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i434",
      version: 434,
      name: "Sector 434"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i435",
      version: 435,
      name: "Sector 435"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i436",
      version: 436,
      name: "Sector 436"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i437",
      version: 437,
      name: "Sector 437"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i438",
      version: 438,
      name: "Sector 438"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i439",
      version: 439,
      name: "Sector 439"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i440",
      version: 440,
      name: "Sector 440"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i441",
      version: 441,
      name: "Sector 441"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i442",
      version: 442,
      name: "Sector 442"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i443",
      version: 443,
      name: "Sector 443"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i444",
      version: 444,
      name: "Sector 444"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i445",
      version: 445,
      name: "Sector 445"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i446",
      version: 446,
      name: "Sector 446"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i447",
      version: 447,
      name: "Sector 447"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i448",
      version: 448,
      name: "Sector 448"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i449",
      version: 449,
      name: "Sector 449"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i450",
      version: 450,
      name: "Sector 450"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i451",
      version: 451,
      name: "Sector 451"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i452",
      version: 452,
      name: "Sector 452"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i453",
      version: 453,
      name: "Sector 453"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i454",
      version: 454,
      name: "Sector 454"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i455",
      version: 455,
      name: "Sector 455"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i456",
      version: 456,
      name: "Sector 456"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i457",
      version: 457,
      name: "Sector 457"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i458",
      version: 458,
      name: "Sector 458"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i459",
      version: 459,
      name: "Sector 459"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i460",
      version: 460,
      name: "Sector 460"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i461",
      version: 461,
      name: "Sector 461"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i462",
      version: 462,
      name: "Sector 462"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i463",
      version: 463,
      name: "Sector 463"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i464",
      version: 464,
      name: "Sector 464"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i465",
      version: 465,
      name: "Sector 465"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i466",
      version: 466,
      name: "Sector 466"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i467",
      version: 467,
      name: "Sector 467"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i468",
      version: 468,
      name: "Sector 468"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i469",
      version: 469,
      name: "Sector 469"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i470",
      version: 470,
      name: "Sector 470"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i471",
      version: 471,
      name: "Sector 471"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i472",
      version: 472,
      name: "Sector 472"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i473",
      version: 473,
      name: "Sector 473"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i474",
      version: 474,
      name: "Sector 474"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i475",
      version: 475,
      name: "Sector 475"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i476",
      version: 476,
      name: "Sector 476"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i477",
      version: 477,
      name: "Sector 477"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i478",
      version: 478,
      name: "Sector 478"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i479",
      version: 479,
      name: "Sector 479"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i480",
      version: 480,
      name: "Sector 480"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i481",
      version: 481,
      name: "Sector 481"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i482",
      version: 482,
      name: "Sector 482"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i483",
      version: 483,
      name: "Sector 483"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i484",
      version: 484,
      name: "Sector 484"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i485",
      version: 485,
      name: "Sector 485"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i486",
      version: 486,
      name: "Sector 486"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i487",
      version: 487,
      name: "Sector 487"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i488",
      version: 488,
      name: "Sector 488"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i489",
      version: 489,
      name: "Sector 489"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i490",
      version: 490,
      name: "Sector 490"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i491",
      version: 491,
      name: "Sector 491"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i492",
      version: 492,
      name: "Sector 492"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i493",
      version: 493,
      name: "Sector 493"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i494",
      version: 494,
      name: "Sector 494"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i495",
      version: 495,
      name: "Sector 495"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i496",
      version: 496,
      name: "Sector 496"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i497",
      version: 497,
      name: "Sector 497"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i498",
      version: 498,
      name: "Sector 498"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i499",
      version: 499,
      name: "Sector 499"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i500",
      version: 500,
      name: "Sector 500"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i501",
      version: 501,
      name: "Sector 501"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i502",
      version: 502,
      name: "Sector 502"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i503",
      version: 503,
      name: "Sector 503"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i504",
      version: 504,
      name: "Sector 504"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i505",
      version: 505,
      name: "Sector 505"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i506",
      version: 506,
      name: "Sector 506"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i507",
      version: 507,
      name: "Sector 507"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i508",
      version: 508,
      name: "Sector 508"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i509",
      version: 509,
      name: "Sector 509"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i510",
      version: 510,
      name: "Sector 510"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i511",
      version: 511,
      name: "Sector 511"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i512",
      version: 512,
      name: "Sector 512"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i513",
      version: 513,
      name: "Sector 513"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i514",
      version: 514,
      name: "Sector 514"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i515",
      version: 515,
      name: "Sector 515"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i516",
      version: 516,
      name: "Sector 516"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i517",
      version: 517,
      name: "Sector 517"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i518",
      version: 518,
      name: "Sector 518"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i519",
      version: 519,
      name: "Sector 519"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i520",
      version: 520,
      name: "Sector 520"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i521",
      version: 521,
      name: "Sector 521"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i522",
      version: 522,
      name: "Sector 522"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i523",
      version: 523,
      name: "Sector 523"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i524",
      version: 524,
      name: "Sector 524"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i525",
      version: 525,
      name: "Sector 525"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i526",
      version: 526,
      name: "Sector 526"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i527",
      version: 527,
      name: "Sector 527"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i528",
      version: 528,
      name: "Sector 528"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i529",
      version: 529,
      name: "Sector 529"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i530",
      version: 530,
      name: "Sector 530"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i531",
      version: 531,
      name: "Sector 531"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i532",
      version: 532,
      name: "Sector 532"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i533",
      version: 533,
      name: "Sector 533"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i534",
      version: 534,
      name: "Sector 534"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i535",
      version: 535,
      name: "Sector 535"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i536",
      version: 536,
      name: "Sector 536"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i537",
      version: 537,
      name: "Sector 537"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i538",
      version: 538,
      name: "Sector 538"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i539",
      version: 539,
      name: "Sector 539"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i540",
      version: 540,
      name: "Sector 540"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i541",
      version: 541,
      name: "Sector 541"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i542",
      version: 542,
      name: "Sector 542"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i543",
      version: 543,
      name: "Sector 543"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i544",
      version: 544,
      name: "Sector 544"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i545",
      version: 545,
      name: "Sector 545"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i546",
      version: 546,
      name: "Sector 546"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i547",
      version: 547,
      name: "Sector 547"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i548",
      version: 548,
      name: "Sector 548"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i549",
      version: 549,
      name: "Sector 549"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i550",
      version: 550,
      name: "Sector 550"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i551",
      version: 551,
      name: "Sector 551"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i552",
      version: 552,
      name: "Sector 552"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i553",
      version: 553,
      name: "Sector 553"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i554",
      version: 554,
      name: "Sector 554"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i555",
      version: 555,
      name: "Sector 555"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i556",
      version: 556,
      name: "Sector 556"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i557",
      version: 557,
      name: "Sector 557"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i558",
      version: 558,
      name: "Sector 558"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i559",
      version: 559,
      name: "Sector 559"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i560",
      version: 560,
      name: "Sector 560"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i561",
      version: 561,
      name: "Sector 561"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i562",
      version: 562,
      name: "Sector 562"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i563",
      version: 563,
      name: "Sector 563"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i564",
      version: 564,
      name: "Sector 564"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i565",
      version: 565,
      name: "Sector 565"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i566",
      version: 566,
      name: "Sector 566"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i567",
      version: 567,
      name: "Sector 567"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i568",
      version: 568,
      name: "Sector 568"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i569",
      version: 569,
      name: "Sector 569"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i570",
      version: 570,
      name: "Sector 570"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i571",
      version: 571,
      name: "Sector 571"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i572",
      version: 572,
      name: "Sector 572"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i573",
      version: 573,
      name: "Sector 573"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i574",
      version: 574,
      name: "Sector 574"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i575",
      version: 575,
      name: "Sector 575"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i576",
      version: 576,
      name: "Sector 576"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i577",
      version: 577,
      name: "Sector 577"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i578",
      version: 578,
      name: "Sector 578"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i579",
      version: 579,
      name: "Sector 579"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i580",
      version: 580,
      name: "Sector 580"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i581",
      version: 581,
      name: "Sector 581"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i582",
      version: 582,
      name: "Sector 582"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i583",
      version: 583,
      name: "Sector 583"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i584",
      version: 584,
      name: "Sector 584"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i585",
      version: 585,
      name: "Sector 585"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i586",
      version: 586,
      name: "Sector 586"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i587",
      version: 587,
      name: "Sector 587"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i588",
      version: 588,
      name: "Sector 588"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i589",
      version: 589,
      name: "Sector 589"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i590",
      version: 590,
      name: "Sector 590"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i591",
      version: 591,
      name: "Sector 591"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i592",
      version: 592,
      name: "Sector 592"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i593",
      version: 593,
      name: "Sector 593"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i594",
      version: 594,
      name: "Sector 594"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i595",
      version: 595,
      name: "Sector 595"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i596",
      version: 596,
      name: "Sector 596"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i597",
      version: 597,
      name: "Sector 597"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i598",
      version: 598,
      name: "Sector 598"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i599",
      version: 599,
      name: "Sector 599"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i600",
      version: 600,
      name: "Sector 600"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i601",
      version: 601,
      name: "Sector 601"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i602",
      version: 602,
      name: "Sector 602"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i603",
      version: 603,
      name: "Sector 603"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i604",
      version: 604,
      name: "Sector 604"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i605",
      version: 605,
      name: "Sector 605"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i606",
      version: 606,
      name: "Sector 606"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i607",
      version: 607,
      name: "Sector 607"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i608",
      version: 608,
      name: "Sector 608"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i609",
      version: 609,
      name: "Sector 609"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i610",
      version: 610,
      name: "Sector 610"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i611",
      version: 611,
      name: "Sector 611"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i612",
      version: 612,
      name: "Sector 612"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i613",
      version: 613,
      name: "Sector 613"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i614",
      version: 614,
      name: "Sector 614"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i615",
      version: 615,
      name: "Sector 615"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i616",
      version: 616,
      name: "Sector 616"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i617",
      version: 617,
      name: "Sector 617"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i618",
      version: 618,
      name: "Sector 618"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i619",
      version: 619,
      name: "Sector 619"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i620",
      version: 620,
      name: "Sector 620"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i621",
      version: 621,
      name: "Sector 621"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i622",
      version: 622,
      name: "Sector 622"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i623",
      version: 623,
      name: "Sector 623"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i624",
      version: 624,
      name: "Sector 624"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i625",
      version: 625,
      name: "Sector 625"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i626",
      version: 626,
      name: "Sector 626"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i627",
      version: 627,
      name: "Sector 627"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i628",
      version: 628,
      name: "Sector 628"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i629",
      version: 629,
      name: "Sector 629"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i630",
      version: 630,
      name: "Sector 630"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i631",
      version: 631,
      name: "Sector 631"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i632",
      version: 632,
      name: "Sector 632"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i633",
      version: 633,
      name: "Sector 633"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i634",
      version: 634,
      name: "Sector 634"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i635",
      version: 635,
      name: "Sector 635"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i636",
      version: 636,
      name: "Sector 636"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i637",
      version: 637,
      name: "Sector 637"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i638",
      version: 638,
      name: "Sector 638"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i639",
      version: 639,
      name: "Sector 639"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i640",
      version: 640,
      name: "Sector 640"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i641",
      version: 641,
      name: "Sector 641"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i642",
      version: 642,
      name: "Sector 642"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i643",
      version: 643,
      name: "Sector 643"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i644",
      version: 644,
      name: "Sector 644"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i645",
      version: 645,
      name: "Sector 645"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i646",
      version: 646,
      name: "Sector 646"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i647",
      version: 647,
      name: "Sector 647"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i648",
      version: 648,
      name: "Sector 648"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i649",
      version: 649,
      name: "Sector 649"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i650",
      version: 650,
      name: "Sector 650"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i651",
      version: 651,
      name: "Sector 651"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i652",
      version: 652,
      name: "Sector 652"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i653",
      version: 653,
      name: "Sector 653"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i654",
      version: 654,
      name: "Sector 654"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i655",
      version: 655,
      name: "Sector 655"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i656",
      version: 656,
      name: "Sector 656"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i657",
      version: 657,
      name: "Sector 657"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i658",
      version: 658,
      name: "Sector 658"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i659",
      version: 659,
      name: "Sector 659"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i660",
      version: 660,
      name: "Sector 660"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i661",
      version: 661,
      name: "Sector 661"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i662",
      version: 662,
      name: "Sector 662"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i663",
      version: 663,
      name: "Sector 663"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i664",
      version: 664,
      name: "Sector 664"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i665",
      version: 665,
      name: "Sector 665"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i666",
      version: 666,
      name: "Sector 666"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i667",
      version: 667,
      name: "Sector 667"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i668",
      version: 668,
      name: "Sector 668"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i669",
      version: 669,
      name: "Sector 669"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i670",
      version: 670,
      name: "Sector 670"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i671",
      version: 671,
      name: "Sector 671"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i672",
      version: 672,
      name: "Sector 672"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i673",
      version: 673,
      name: "Sector 673"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i674",
      version: 674,
      name: "Sector 674"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i675",
      version: 675,
      name: "Sector 675"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i676",
      version: 676,
      name: "Sector 676"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i677",
      version: 677,
      name: "Sector 677"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i678",
      version: 678,
      name: "Sector 678"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i679",
      version: 679,
      name: "Sector 679"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i680",
      version: 680,
      name: "Sector 680"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i681",
      version: 681,
      name: "Sector 681"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i682",
      version: 682,
      name: "Sector 682"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i683",
      version: 683,
      name: "Sector 683"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i684",
      version: 684,
      name: "Sector 684"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i685",
      version: 685,
      name: "Sector 685"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i686",
      version: 686,
      name: "Sector 686"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i687",
      version: 687,
      name: "Sector 687"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i688",
      version: 688,
      name: "Sector 688"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i689",
      version: 689,
      name: "Sector 689"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i690",
      version: 690,
      name: "Sector 690"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i691",
      version: 691,
      name: "Sector 691"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i692",
      version: 692,
      name: "Sector 692"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i693",
      version: 693,
      name: "Sector 693"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i694",
      version: 694,
      name: "Sector 694"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i695",
      version: 695,
      name: "Sector 695"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i696",
      version: 696,
      name: "Sector 696"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i697",
      version: 697,
      name: "Sector 697"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i698",
      version: 698,
      name: "Sector 698"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i699",
      version: 699,
      name: "Sector 699"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i700",
      version: 700,
      name: "Sector 700"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i701",
      version: 701,
      name: "Sector 701"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i702",
      version: 702,
      name: "Sector 702"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i703",
      version: 703,
      name: "Sector 703"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i704",
      version: 704,
      name: "Sector 704"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i705",
      version: 705,
      name: "Sector 705"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i706",
      version: 706,
      name: "Sector 706"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i707",
      version: 707,
      name: "Sector 707"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i708",
      version: 708,
      name: "Sector 708"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i709",
      version: 709,
      name: "Sector 709"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i710",
      version: 710,
      name: "Sector 710"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i711",
      version: 711,
      name: "Sector 711"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i712",
      version: 712,
      name: "Sector 712"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i713",
      version: 713,
      name: "Sector 713"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i714",
      version: 714,
      name: "Sector 714"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i715",
      version: 715,
      name: "Sector 715"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i716",
      version: 716,
      name: "Sector 716"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i717",
      version: 717,
      name: "Sector 717"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i718",
      version: 718,
      name: "Sector 718"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i719",
      version: 719,
      name: "Sector 719"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i720",
      version: 720,
      name: "Sector 720"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i721",
      version: 721,
      name: "Sector 721"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i722",
      version: 722,
      name: "Sector 722"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i723",
      version: 723,
      name: "Sector 723"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i724",
      version: 724,
      name: "Sector 724"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i725",
      version: 725,
      name: "Sector 725"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i726",
      version: 726,
      name: "Sector 726"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i727",
      version: 727,
      name: "Sector 727"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i728",
      version: 728,
      name: "Sector 728"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i729",
      version: 729,
      name: "Sector 729"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i730",
      version: 730,
      name: "Sector 730"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i731",
      version: 731,
      name: "Sector 731"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i732",
      version: 732,
      name: "Sector 732"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i733",
      version: 733,
      name: "Sector 733"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i734",
      version: 734,
      name: "Sector 734"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i735",
      version: 735,
      name: "Sector 735"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i736",
      version: 736,
      name: "Sector 736"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i737",
      version: 737,
      name: "Sector 737"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i738",
      version: 738,
      name: "Sector 738"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i739",
      version: 739,
      name: "Sector 739"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i740",
      version: 740,
      name: "Sector 740"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i741",
      version: 741,
      name: "Sector 741"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i742",
      version: 742,
      name: "Sector 742"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i743",
      version: 743,
      name: "Sector 743"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i744",
      version: 744,
      name: "Sector 744"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i745",
      version: 745,
      name: "Sector 745"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i746",
      version: 746,
      name: "Sector 746"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i747",
      version: 747,
      name: "Sector 747"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i748",
      version: 748,
      name: "Sector 748"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i749",
      version: 749,
      name: "Sector 749"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i750",
      version: 750,
      name: "Sector 750"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i751",
      version: 751,
      name: "Sector 751"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i752",
      version: 752,
      name: "Sector 752"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i753",
      version: 753,
      name: "Sector 753"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i754",
      version: 754,
      name: "Sector 754"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i755",
      version: 755,
      name: "Sector 755"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i756",
      version: 756,
      name: "Sector 756"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i757",
      version: 757,
      name: "Sector 757"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i758",
      version: 758,
      name: "Sector 758"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i759",
      version: 759,
      name: "Sector 759"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i760",
      version: 760,
      name: "Sector 760"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i761",
      version: 761,
      name: "Sector 761"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i762",
      version: 762,
      name: "Sector 762"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i763",
      version: 763,
      name: "Sector 763"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i764",
      version: 764,
      name: "Sector 764"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i765",
      version: 765,
      name: "Sector 765"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i766",
      version: 766,
      name: "Sector 766"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i767",
      version: 767,
      name: "Sector 767"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i768",
      version: 768,
      name: "Sector 768"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i769",
      version: 769,
      name: "Sector 769"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i770",
      version: 770,
      name: "Sector 770"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i771",
      version: 771,
      name: "Sector 771"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i772",
      version: 772,
      name: "Sector 772"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i773",
      version: 773,
      name: "Sector 773"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i774",
      version: 774,
      name: "Sector 774"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i775",
      version: 775,
      name: "Sector 775"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i776",
      version: 776,
      name: "Sector 776"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i777",
      version: 777,
      name: "Sector 777"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i778",
      version: 778,
      name: "Sector 778"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i779",
      version: 779,
      name: "Sector 779"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i780",
      version: 780,
      name: "Sector 780"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i781",
      version: 781,
      name: "Sector 781"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i782",
      version: 782,
      name: "Sector 782"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i783",
      version: 783,
      name: "Sector 783"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i784",
      version: 784,
      name: "Sector 784"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i785",
      version: 785,
      name: "Sector 785"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i786",
      version: 786,
      name: "Sector 786"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i787",
      version: 787,
      name: "Sector 787"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i788",
      version: 788,
      name: "Sector 788"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i789",
      version: 789,
      name: "Sector 789"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i790",
      version: 790,
      name: "Sector 790"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i791",
      version: 791,
      name: "Sector 791"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i792",
      version: 792,
      name: "Sector 792"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i793",
      version: 793,
      name: "Sector 793"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i794",
      version: 794,
      name: "Sector 794"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i795",
      version: 795,
      name: "Sector 795"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i796",
      version: 796,
      name: "Sector 796"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i797",
      version: 797,
      name: "Sector 797"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i798",
      version: 798,
      name: "Sector 798"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i799",
      version: 799,
      name: "Sector 799"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i800",
      version: 800,
      name: "Sector 800"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i801",
      version: 801,
      name: "Sector 801"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i802",
      version: 802,
      name: "Sector 802"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i803",
      version: 803,
      name: "Sector 803"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i804",
      version: 804,
      name: "Sector 804"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i805",
      version: 805,
      name: "Sector 805"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i806",
      version: 806,
      name: "Sector 806"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i807",
      version: 807,
      name: "Sector 807"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i808",
      version: 808,
      name: "Sector 808"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i809",
      version: 809,
      name: "Sector 809"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i810",
      version: 810,
      name: "Sector 810"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i811",
      version: 811,
      name: "Sector 811"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i812",
      version: 812,
      name: "Sector 812"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i813",
      version: 813,
      name: "Sector 813"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i814",
      version: 814,
      name: "Sector 814"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i815",
      version: 815,
      name: "Sector 815"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i816",
      version: 816,
      name: "Sector 816"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i817",
      version: 817,
      name: "Sector 817"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i818",
      version: 818,
      name: "Sector 818"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i819",
      version: 819,
      name: "Sector 819"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i820",
      version: 820,
      name: "Sector 820"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i821",
      version: 821,
      name: "Sector 821"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i822",
      version: 822,
      name: "Sector 822"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i823",
      version: 823,
      name: "Sector 823"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i824",
      version: 824,
      name: "Sector 824"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i825",
      version: 825,
      name: "Sector 825"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i826",
      version: 826,
      name: "Sector 826"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i827",
      version: 827,
      name: "Sector 827"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i828",
      version: 828,
      name: "Sector 828"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i829",
      version: 829,
      name: "Sector 829"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i830",
      version: 830,
      name: "Sector 830"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i831",
      version: 831,
      name: "Sector 831"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i832",
      version: 832,
      name: "Sector 832"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i833",
      version: 833,
      name: "Sector 833"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i834",
      version: 834,
      name: "Sector 834"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i835",
      version: 835,
      name: "Sector 835"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i836",
      version: 836,
      name: "Sector 836"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i837",
      version: 837,
      name: "Sector 837"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i838",
      version: 838,
      name: "Sector 838"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i839",
      version: 839,
      name: "Sector 839"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i840",
      version: 840,
      name: "Sector 840"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i841",
      version: 841,
      name: "Sector 841"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i842",
      version: 842,
      name: "Sector 842"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i843",
      version: 843,
      name: "Sector 843"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i844",
      version: 844,
      name: "Sector 844"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i845",
      version: 845,
      name: "Sector 845"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i846",
      version: 846,
      name: "Sector 846"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i847",
      version: 847,
      name: "Sector 847"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i848",
      version: 848,
      name: "Sector 848"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i849",
      version: 849,
      name: "Sector 849"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i850",
      version: 850,
      name: "Sector 850"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i851",
      version: 851,
      name: "Sector 851"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i852",
      version: 852,
      name: "Sector 852"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i853",
      version: 853,
      name: "Sector 853"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i854",
      version: 854,
      name: "Sector 854"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i855",
      version: 855,
      name: "Sector 855"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i856",
      version: 856,
      name: "Sector 856"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i857",
      version: 857,
      name: "Sector 857"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i858",
      version: 858,
      name: "Sector 858"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i859",
      version: 859,
      name: "Sector 859"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i860",
      version: 860,
      name: "Sector 860"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i861",
      version: 861,
      name: "Sector 861"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i862",
      version: 862,
      name: "Sector 862"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i863",
      version: 863,
      name: "Sector 863"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i864",
      version: 864,
      name: "Sector 864"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i865",
      version: 865,
      name: "Sector 865"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i866",
      version: 866,
      name: "Sector 866"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i867",
      version: 867,
      name: "Sector 867"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i868",
      version: 868,
      name: "Sector 868"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i869",
      version: 869,
      name: "Sector 869"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i870",
      version: 870,
      name: "Sector 870"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i871",
      version: 871,
      name: "Sector 871"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i872",
      version: 872,
      name: "Sector 872"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i873",
      version: 873,
      name: "Sector 873"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i874",
      version: 874,
      name: "Sector 874"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i875",
      version: 875,
      name: "Sector 875"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i876",
      version: 876,
      name: "Sector 876"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i877",
      version: 877,
      name: "Sector 877"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i878",
      version: 878,
      name: "Sector 878"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i879",
      version: 879,
      name: "Sector 879"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i880",
      version: 880,
      name: "Sector 880"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i881",
      version: 881,
      name: "Sector 881"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i882",
      version: 882,
      name: "Sector 882"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i883",
      version: 883,
      name: "Sector 883"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i884",
      version: 884,
      name: "Sector 884"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i885",
      version: 885,
      name: "Sector 885"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i886",
      version: 886,
      name: "Sector 886"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i887",
      version: 887,
      name: "Sector 887"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i888",
      version: 888,
      name: "Sector 888"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i889",
      version: 889,
      name: "Sector 889"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i890",
      version: 890,
      name: "Sector 890"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i891",
      version: 891,
      name: "Sector 891"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i892",
      version: 892,
      name: "Sector 892"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i893",
      version: 893,
      name: "Sector 893"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i894",
      version: 894,
      name: "Sector 894"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i895",
      version: 895,
      name: "Sector 895"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i896",
      version: 896,
      name: "Sector 896"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i897",
      version: 897,
      name: "Sector 897"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i898",
      version: 898,
      name: "Sector 898"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i899",
      version: 899,
      name: "Sector 899"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i900",
      version: 900,
      name: "Sector 900"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i901",
      version: 901,
      name: "Sector 901"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i902",
      version: 902,
      name: "Sector 902"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i903",
      version: 903,
      name: "Sector 903"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i904",
      version: 904,
      name: "Sector 904"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i905",
      version: 905,
      name: "Sector 905"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i906",
      version: 906,
      name: "Sector 906"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i907",
      version: 907,
      name: "Sector 907"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i908",
      version: 908,
      name: "Sector 908"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i909",
      version: 909,
      name: "Sector 909"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i910",
      version: 910,
      name: "Sector 910"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i911",
      version: 911,
      name: "Sector 911"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i912",
      version: 912,
      name: "Sector 912"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i913",
      version: 913,
      name: "Sector 913"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i914",
      version: 914,
      name: "Sector 914"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i915",
      version: 915,
      name: "Sector 915"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i916",
      version: 916,
      name: "Sector 916"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i917",
      version: 917,
      name: "Sector 917"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i918",
      version: 918,
      name: "Sector 918"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i919",
      version: 919,
      name: "Sector 919"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i920",
      version: 920,
      name: "Sector 920"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i921",
      version: 921,
      name: "Sector 921"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i922",
      version: 922,
      name: "Sector 922"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i923",
      version: 923,
      name: "Sector 923"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i924",
      version: 924,
      name: "Sector 924"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i925",
      version: 925,
      name: "Sector 925"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i926",
      version: 926,
      name: "Sector 926"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i927",
      version: 927,
      name: "Sector 927"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i928",
      version: 928,
      name: "Sector 928"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i929",
      version: 929,
      name: "Sector 929"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i930",
      version: 930,
      name: "Sector 930"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i931",
      version: 931,
      name: "Sector 931"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i932",
      version: 932,
      name: "Sector 932"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i933",
      version: 933,
      name: "Sector 933"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i934",
      version: 934,
      name: "Sector 934"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i935",
      version: 935,
      name: "Sector 935"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i936",
      version: 936,
      name: "Sector 936"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i937",
      version: 937,
      name: "Sector 937"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i938",
      version: 938,
      name: "Sector 938"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i939",
      version: 939,
      name: "Sector 939"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i940",
      version: 940,
      name: "Sector 940"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i941",
      version: 941,
      name: "Sector 941"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i942",
      version: 942,
      name: "Sector 942"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i943",
      version: 943,
      name: "Sector 943"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i944",
      version: 944,
      name: "Sector 944"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i945",
      version: 945,
      name: "Sector 945"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i946",
      version: 946,
      name: "Sector 946"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i947",
      version: 947,
      name: "Sector 947"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i948",
      version: 948,
      name: "Sector 948"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i949",
      version: 949,
      name: "Sector 949"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i950",
      version: 950,
      name: "Sector 950"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i951",
      version: 951,
      name: "Sector 951"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i952",
      version: 952,
      name: "Sector 952"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i953",
      version: 953,
      name: "Sector 953"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i954",
      version: 954,
      name: "Sector 954"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i955",
      version: 955,
      name: "Sector 955"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i956",
      version: 956,
      name: "Sector 956"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i957",
      version: 957,
      name: "Sector 957"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i958",
      version: 958,
      name: "Sector 958"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i959",
      version: 959,
      name: "Sector 959"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i960",
      version: 960,
      name: "Sector 960"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i961",
      version: 961,
      name: "Sector 961"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i962",
      version: 962,
      name: "Sector 962"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i963",
      version: 963,
      name: "Sector 963"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i964",
      version: 964,
      name: "Sector 964"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i965",
      version: 965,
      name: "Sector 965"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i966",
      version: 966,
      name: "Sector 966"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i967",
      version: 967,
      name: "Sector 967"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i968",
      version: 968,
      name: "Sector 968"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i969",
      version: 969,
      name: "Sector 969"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i970",
      version: 970,
      name: "Sector 970"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i971",
      version: 971,
      name: "Sector 971"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i972",
      version: 972,
      name: "Sector 972"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i973",
      version: 973,
      name: "Sector 973"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i974",
      version: 974,
      name: "Sector 974"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i975",
      version: 975,
      name: "Sector 975"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i976",
      version: 976,
      name: "Sector 976"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i977",
      version: 977,
      name: "Sector 977"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i978",
      version: 978,
      name: "Sector 978"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i979",
      version: 979,
      name: "Sector 979"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i980",
      version: 980,
      name: "Sector 980"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i981",
      version: 981,
      name: "Sector 981"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i982",
      version: 982,
      name: "Sector 982"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i983",
      version: 983,
      name: "Sector 983"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i984",
      version: 984,
      name: "Sector 984"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i985",
      version: 985,
      name: "Sector 985"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i986",
      version: 986,
      name: "Sector 986"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i987",
      version: 987,
      name: "Sector 987"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i988",
      version: 988,
      name: "Sector 988"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i989",
      version: 989,
      name: "Sector 989"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i990",
      version: 990,
      name: "Sector 990"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i991",
      version: 991,
      name: "Sector 991"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i992",
      version: 992,
      name: "Sector 992"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i993",
      version: 993,
      name: "Sector 993"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i994",
      version: 994,
      name: "Sector 994"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i995",
      version: 995,
      name: "Sector 995"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i996",
      version: 996,
      name: "Sector 996"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i997",
      version: 997,
      name: "Sector 997"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i998",
      version: 998,
      name: "Sector 998"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i999",
      version: 999,
      name: "Sector 999"
    })

    given(:industry_added, %{
      tree_id: "directory",
      industry_id: "i1000",
      version: 1000,
      name: "Sector 1000"
    })

    given(:industry_archived, %{
      tree_id: "directory",
      industry_id: "i1",
      version: 1001,
      affected_ids: ["i1"]
    })

    command(:add_industry, %{
      tree_id: "directory",
      expected_version: 1001,
      industry_id: "i1001",
      name: "Additional sector"
    })

    rejected(:bounded_industry_count)
  end
end
