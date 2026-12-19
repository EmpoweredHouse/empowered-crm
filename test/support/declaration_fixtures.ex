defmodule Crm.DeclarationFixtures do
  @moduledoc "Credentialed examples for the mixed declaration gate."
  import CrmWeb.ApiCase

  @formula_reads ~w(crm.list_metrics crm.find_metric crm.list_companies crm.find_company crm.find_custom_field crm.list_company_custom_values)
  @view_reads ~w(crm.list_opportunities crm.find_opportunity)
  @deal_view %{definition: ~s|{"stages":["proposal"]}|}
  @spec requests(String.t(), String.t()) :: map()
  def requests("save_opportunity_view", _) do
    %{
      success: @deal_view,
      rejection: %{},
      read_grants: @view_reads,
      refusals: %{
        "opportunity_view_definition_safe" => %{definition: ~s|{"stages":["new","new"]}|},
        "opportunity_view_definition_available" => %{
          definition:
            Jason.encode!(%{"company_id" => Ecto.UUID.generate(), "stages" => ["proposal"]})
        }
      }
    }
  end

  def requests("revise_opportunity_view", token) do
    id = create(token, "crm.save_opportunity_view", @deal_view, "opportunity_view_id")

    other =
      create(
        member("other-author"),
        "crm.save_opportunity_view",
        Map.put(@deal_view, :shared, true),
        "opportunity_view_id"
      )

    p = %{
      opportunity_view_id: id,
      expected_revision: 1,
      shared: true,
      definition: ~s|{"stages":["meeting","proposal"]}|
    }

    %{
      success: p,
      rejection: %{},
      read_grants: @view_reads,
      refusals: %{
        "opportunity_view_author_only" => %{p | opportunity_view_id: other},
        "opportunity_view_revision_current" => %{p | expected_revision: 0}
      }
    }
  end

  def requests("list_opportunity_views", token) do
    import Ecto.Query

    create(
      member("private-author"),
      "crm.save_opportunity_view",
      @deal_view,
      "opportunity_view_id"
    )

    create(token, "crm.save_opportunity_view", @deal_view, "opportunity_view_id")
    # Earlier command examples share this sandbox. Independently fold their authenticated events.
    events =
      Crm.Repo.all(
        from e in EhosContract.Event,
          where: e.contract == "crm.opportunity_views",
          order_by: e.position
      )

    expected =
      events
      |> Enum.map(&EhosContract.Consumer.decode!/1)
      |> Map.new(&{&1.opportunity_view_id, &1})
      |> Enum.flat_map(fn {id, e} ->
        if e.shared or e.author_id == "declaration-member",
          do: [
            %{
              "opportunity_view_id" => id,
              "revision" => e.revision,
              "definition" => e.definition,
              "shared" => e.shared
            }
          ],
          else: []
      end)

    %{success: %{page: 1, page_size: 20}, read_grants: @view_reads, expected: expected}
  end

  def requests("resolve_opportunity_view", token) do
    company = account(token).company_id
    json = Jason.encode!(%{"company_id" => company, "stages" => ["proposal"]})
    id = create(token, "crm.save_opportunity_view", %{definition: json}, "opportunity_view_id")

    deal =
      create(
        token,
        "crm.create_opportunity",
        %{stage: "proposal", company_id: company},
        "opportunity_id"
      )

    create(token, "crm.create_opportunity", %{stage: "proposal"}, "opportunity_id")

    %{
      success: %{opportunity_view_id: id},
      read_grants: @view_reads ++ ~w(crm.list_companies crm.find_company),
      expected: %{
        "opportunity_view_id" => id,
        "revision" => 1,
        "definition" => json,
        "opportunity_ids" => [deal]
      }
    }
  end

  def requests("list_company_qualifications", t) do
    a = qualification(t)
    b = qualification(t)
    trash = account(t)
    qualify(t, "icp", Map.put(a, :icp, false))
    qualify(t, "employee_count", Map.put(a, :employee_count, 0))

    accepted(
      command(t, "crm.delete_company", %{company_id: trash.company_id}, Ecto.UUID.generate())
    )

    %{
      success: %{record_ids: Enum.join([b.company_id, trash.company_id, a.company_id], ",")},
      read_grants: ~w(crm.list_companies crm.find_company),
      expected: [qualification_row(a, false, 0, 1), qualification_row(b, nil, nil, 0)]
    }
  end

  def requests("set_company_icp", t) do
    stale = qualification(t)

    for op <- ["delete", "restore"],
        do:
          accepted(
            command(t, "crm.#{op}_company", %{company_id: stale.company_id}, Ecto.UUID.generate())
          )

    qualification_case(Map.put(qualification(t), :icp, false), %{
      "company_qualification_revision_current" => Map.put(stale, :icp, true)
    })
  end

  def requests("set_company_employee_count", t) do
    p = Map.put(qualification(t), :employee_count, 0)
    qualification_case(p, %{"valid_company_employee_count" => %{p | employee_count: -1}})
  end

  def requests("set_company_industry", t) do
    old = qualification_node()
    archive_node(industry_admin(), old.expected_tree_version, old.industry_id)
    p = Map.merge(qualification(t), qualification_node())

    qualification_case(
      p,
      %{
        "company_industry_tree_current" => %{
          p
          | expected_tree_version: p.expected_tree_version - 1
        },
        "company_industry_available" => %{p | industry_id: old.industry_id}
      },
      true
    )
  end

  def requests("clear_company_" <> field, t) when field in ~w(icp employee_count industry) do
    p = qualification(t)

    attrs =
      case field do
        "icp" -> %{icp: false}
        "employee_count" -> %{employee_count: 0}
        "industry" -> qualification_node()
      end

    qualify(t, field, Map.merge(p, attrs))

    if field == "industry",
      do: archive_node(industry_admin(), attrs.expected_tree_version, attrs.industry_id)

    refusals =
      if field == "icp", do: %{"company_qualification_present" => qualification(t)}, else: %{}

    qualification_case(%{p | expected_revision: 1}, refusals, field == "industry")
  end

  def requests("confirm_booking", token) do
    p = booking_order(token)
    used = booking_confirmed(token)
    other = account(token)
    l = hd(Jason.decode!(p.lines_json)["lines"])

    daily =
      Map.merge(l, %{"basis" => "daily", "kind" => "ta_position", "benchmark_revision" => 2})

    %{
      success: p,
      rejection: %{},
      read_grants: booking_reads(),
      refusals: %{
        "booking_confirmation_required" => %{p | confirmed: false},
        "booking_identity_available" => %{p | booking_id: used.booking_id},
        "booking_source_valid" => %{p | company_id: other.company_id},
        "booking_terms_valid" => %{p | lines_json: Jason.encode!(%{format: 1, lines: [l, l]})},
        "booking_benchmark_current" => %{
          p
          | lines_json: Jason.encode!(%{format: 1, lines: [daily]})
        }
      }
    }
  end

  def requests("correct_booking", token) do
    p = booking_correction(booking_confirmed(token))
    stale = booking_correction(booking_confirmed(token))

    for action <- ["crm.delete_company", "crm.restore_company"] do
      accepted(command(token, action, %{company_id: stale.company_id}, Ecto.UUID.generate()))
    end

    %{
      success: p,
      rejection: %{},
      read_grants: booking_reads(),
      refusals: %{
        "booking_revision_current" => %{p | expected_revision: 0},
        "booking_versions_current" => %{stale | expected_company_version: 3}
      }
    }
  end

  def requests("withdraw_booking", token) do
    p = booking_withdrawal(booking_confirmed(token))
    prior = booking_withdrawal(booking_confirmed(token))
    accepted(command(token, "crm.withdraw_booking", prior, Ecto.UUID.generate()))

    %{
      success: p,
      rejection: %{},
      read_grants: booking_reads() -- ["crm.find_booking_day_benchmark"],
      refusals: %{"booking_is_confirmed" => %{prior | expected_revision: 2}}
    }
  end

  def requests("set_booking_day_benchmark", _) do
    p = %{
      benchmark_id: "2026",
      expected_revision: 0,
      annual_days: 227,
      source_code: "plan-2026",
      confirmed: true
    }

    seed = %{p | benchmark_id: "2025", source_code: "plan-2025"}

    token =
      EhosContract.Auth.Testing.credential(
        "planner",
        ~w(crm.set_booking_day_benchmark crm.find_booking_day_benchmark)
      )

    accepted(command(token, "crm.set_booking_day_benchmark", seed, Ecto.UUID.generate()))

    %{
      success: p,
      rejection: %{},
      read_grants: ["crm.find_booking_day_benchmark"],
      refusals: %{
        "booking_benchmark_valid" => %{p | annual_days: 366},
        "booking_benchmark_revision_current" => seed
      }
    }
  end

  def requests("find_booking_day_benchmark", _),
    do: %{
      success: %{benchmark_id: "2026"},
      expected: %{"benchmark_id" => "2026", "annual_days" => 227, "revision" => 1}
    }

  def requests("find_booking", token) do
    p = booking_confirmed(token)

    %{
      success: %{booking_id: p.booking_id},
      read_grants: booking_directory(),
      expected: %{
        "booking_id" => p.booking_id,
        "revision" => 1,
        "lines_json" => p.lines_json,
        "status" => "confirmed"
      }
    }
  end

  def requests("find_company_abv", token) do
    a = enabled_metric(%{key: "abv"})
    manager = EhosContract.Auth.Testing.credential("manager", ["crm.set_reporting_currency"])

    accepted(
      command(
        manager,
        "crm.set_reporting_currency",
        %{reporting_id: "organization", expected_revision: 0, currency_code: "PLN"},
        Ecto.UUID.generate()
      )
    )

    p = booking_confirmed(token)

    %{
      success: %{company_id: p.company_id, surface: "detail"},
      read_grants:
        booking_reads() ++ ~w(crm.find_reporting_currency crm.list_metrics crm.find_metric),
      expected: %{
        "company_id" => p.company_id,
        "metric_id" => a.metric_id,
        "state" => "known",
        "total_micros" => 80_000_000_000
      }
    }
  end

  def requests("set_reporting_currency", _) do
    choice = %{reporting_id: "organization", expected_revision: 0, currency_code: "PLN"}

    %{
      success: choice,
      rejection: %{},
      refusals: %{
        "organization_reporting_identity" => %{choice | reporting_id: "other"},
        "current_reporting_revision" => %{choice | expected_revision: 1},
        "supported_reporting_currency" => %{choice | currency_code: "RUB"}
      }
    }
  end

  def requests("find_reporting_currency", _) do
    %{
      success: %{},
      expected: %{
        "reporting_id" => "organization",
        "revision" => 1,
        "currency_code" => "PLN",
        "policy_version" => 1
      }
    }
  end

  def requests("select_main_contact", token) do
    {company, person} = employee(token)
    {_, outsider} = employee(token)
    stale = selection(token, company, person)
    accepted(command(token, "crm.select_main_contact", stale))

    %{
      success: selection(token, company, person),
      rejection: %{},
      refusals: %{
        "main_contact_is_active_employee" => selection(token, company, outsider),
        "main_contact_revision_is_current" => stale
      }
    }
  end

  def requests("clear_main_contact", token) do
    {company, person} = employee(token)
    {empty, _} = employee(token)
    accepted(command(token, "crm.select_main_contact", selection(token, company, person)))

    %{
      success: clear(token, company),
      rejection: %{},
      refusals: %{"main_contact_is_present" => clear(token, empty)}
    }
  end

  def requests("find_company_main_contact", token) do
    {company, person} = employee(token)
    {other, outsider} = employee(token)
    accepted(command(token, "crm.select_main_contact", selection(token, other, outsider)))
    accepted(command(token, "crm.select_main_contact", selection(token, company, person)))

    %{
      success: %{company_id: company},
      read_grants: ~w(crm.list_companies crm.find_company crm.list_people crm.find_person),
      expected: %{"company_id" => company, "person_id" => person}
    }
  end

  def requests("claim_person_ownership", token) do
    %{
      success: person(token),
      rejection: %{},
      refusals: %{"only_an_unowned_person" => claimed(token, "other-owner")}
    }
  end

  def requests("release_person_ownership", token) do
    params = person(token)
    accepted(command(token, "crm.claim_person_ownership", params))

    %{
      success: params,
      rejection: %{},
      refusals: %{"only_the_person_owner" => claimed(token, "other-owner")}
    }
  end

  def requests("find_person_ownership", token) do
    claimed(token, "other-owner")
    params = claimed(token, "expected-owner")

    %{
      success: params,
      read_grants: ["crm.find_person"],
      expected: %{"person_id" => params.person_id, "owner_id" => "expected-owner"}
    }
  end

  @company ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
  @people ~s|{"columns":["name","job"],"dir":"asc","filter":{"field":"job_title","op":"unknown"},"sort":"name","version":1}|
  @publication %{kind: "company", definition: @company}
  @company_reads ~w(crm.page_companies crm.list_companies crm.find_company)

  def requests("publish_workspace_view", _) do
    literal = String.replace(@company, ~s|"op":"unknown"|, ~s|"op":"eq","value":"Private"|)

    %{
      success: @publication,
      rejection: %{},
      refusals: %{
        "workspace_view_definition_is_safe" => %{@publication | definition: literal},
        "workspace_view_definition_is_available" => %{
          @publication
          | definition: String.replace(@company, "domain_name", "job_title")
        }
      }
    }
  end

  def requests("revise_workspace_view", token) do
    foreign = member("other-publisher") |> published()
    withdrawn = published(token)
    accepted(command(token, "crm.withdraw_workspace_view", withdrawn))

    %{
      success: revision(published(token)),
      rejection: %{},
      refusals: %{
        "workspace_view_author_only" => revision(foreign),
        "workspace_view_is_active" => revision(%{withdrawn | expected_revision: 2})
      }
    }
  end

  def requests("withdraw_workspace_view", token) do
    stale = published(token)
    accepted(command(token, "crm.revise_workspace_view", revision(stale)))

    %{
      success: published(token),
      rejection: %{},
      refusals: %{"workspace_view_revision_is_current" => stale}
    }
  end

  def requests("find_workspace_view", token) do
    id = published(token).workspace_view_id

    %{
      success: %{workspace_view_id: id},
      read_grants: @company_reads,
      expected: expected_view(id, @publication)
    }
  end

  def requests("list_workspace_views", token) do
    published(token)

    views =
      for dir <- ["asc", "desc"] do
        publication = %{kind: "person", definition: String.replace(@people, "asc", dir)}
        id = create(token, "crm.publish_workspace_view", publication, "workspace_view_id")
        expected_view(id, publication)
      end

    %{
      success: %{kind: "person", page: 1, page_size: 25},
      read_grants: ~w(crm.page_people crm.list_people crm.find_person),
      expected: views
    }
  end

  def requests("set_account_brief", token) do
    params = Map.put(account(token), :brief, "Review in May")
    accepted(command(token, "crm.set_account_brief", params))
    current = %{params | expected_revision: 1}

    %{
      success: %{current | brief: "Review in June"},
      rejection: %{},
      refusals: %{
        "valid_account_brief" => %{current | brief: String.duplicate("x", 2001)},
        "current_account_field_revision" => params
      }
    }
  end

  def requests("set_account_rating", token) do
    params = Map.put(account(token), :rating, 4)

    %{
      success: params,
      rejection: %{},
      refusals: %{"valid_account_rating" => %{params | rating: 6}}
    }
  end

  def requests("clear_account_rating", token) do
    params = account(token)
    accepted(command(token, "crm.set_account_rating", Map.put(params, :rating, 3)))
    %{success: %{params | expected_revision: 1}, rejection: %{}}
  end

  def requests("set_account_tags", token) do
    params = Map.put(account(token), :tags, [" Retail ", "RETAIL"])

    %{
      success: params,
      rejection: %{},
      refusals: %{"valid_account_tags" => %{params | tags: [" "]}}
    }
  end

  def requests("find_account_context", token) do
    params = account(token)
    accepted(command(token, "crm.set_account_brief", Map.put(account(token), :brief, "Separate")))
    accepted(command(token, "crm.set_account_brief", Map.put(params, :brief, "May")))
    accepted(command(token, "crm.set_account_rating", Map.put(params, :rating, 4)))

    accepted(
      command(
        token,
        "crm.set_account_tags",
        Map.put(params, :tags, [" Retail ", "retail", "Local"])
      )
    )

    %{
      success: %{company_id: params.company_id},
      read_grants: ["crm.find_company"],
      expected: %{
        "company_id" => params.company_id,
        "brief" => "May",
        "rating" => 4,
        "tags" => ["Retail", "Local"],
        "brief_revision" => 1,
        "rating_revision" => 1,
        "tags_revision" => 1
      }
    }
  end

  def requests("define_custom_field", _) do
    a = seed_field("company")
    b = field_input("company")
    fresh = %{b | field_type: "boolean", constraints: "{}"}

    %{
      success: b,
      rejection: %{},
      refusals: %{
        "supported_field_kind" => %{fresh | field_type: "formula"},
        "unique_field_key" => %{fresh | key: a.key},
        "unique_field_name" => %{fresh | name: String.upcase(a.name)},
        "immutable_field_identity" => %{fresh | field_id: a.field_id},
        "valid_field_constraints" => %{b | constraints: choices(1)},
        "permitted_field_access" => %{fresh | read_scope: "everyone"}
      }
    }
  end

  def requests("revise_custom_field", _) do
    a = seed_field("company")
    b = seed_field("company")
    c = seed_field("company")
    change_field("revise", rename(b))
    change_field("archive", archive(c))

    %{
      success: rename(a),
      rejection: %{},
      refusals: %{
        "compatible_field_revision" => %{rename(a) | constraints: choices(2)},
        "current_field_version" => rename(b),
        "active_custom_field" => %{rename(c) | expected_version: 2}
      }
    }
  end

  def requests("archive_custom_field", token) do
    a = seed_field("company")
    b = seed_field("company")
    reference(token, a)

    %{
      success: archive(b),
      rejection: %{},
      refusals: %{"no_unresolved_field_dependencies" => archive(a)}
    }
  end

  def requests("list_custom_fields", _) do
    seed_field("company")
    rows = for _ <- 1..2, do: expected_field(seed_field("person"))

    %{
      success: %{record_kind: "person", status: "active", cursor: "start", limit: 25},
      read_grants: ~w(crm.list_people crm.find_person),
      expected: rows
    }
  end

  def requests("find_custom_field", _) do
    a = seed_field("company")
    change_field("revise", rename(a))

    %{
      success: %{field_id: a.field_id, version: 1},
      read_grants: ~w(crm.list_companies crm.find_company),
      expected: expected_field(a)
    }
  end

  def requests("custom_field_dependencies", token) do
    a = seed_field("company")
    reference(token, a)

    %{
      success: %{field_id: a.field_id},
      expected: %{"field_id" => a.field_id, "status" => "blocked"}
    }
  end

  def requests("save_metric_formula", _) do
    {p, _} = formula_seed(nil)
    %{success: p, rejection: %{p | formula_json: "{}"}, read_grants: @formula_reads}
  end

  def requests("activate_metric_formula", _) do
    {p, _} = formula_seed(nil)
    a = save_formula(p)
    %{success: a, rejection: %{a | confirmed: false}, read_grants: @formula_reads}
  end

  def requests("find_metric_formula", _) do
    {p, _} = formula_seed(nil)
    a = save_formula(p)

    %{
      success: Map.take(p, [:metric_id, :version]),
      read_grants: @formula_reads,
      expected: %{
        "metric_id" => p.metric_id,
        "version" => 1,
        "revision" => 2,
        "enabled" => false,
        "formula_json" => p.formula_json,
        "review_digest" => a.review_digest,
        "validation_status" => "passing"
      }
    }
  end

  def requests("define_metric", _) do
    a = metric_seed(%{})
    p = metric_input(%{})
    invalid = %{p | definition: %{p.definition | output_type: "percent"}}

    %{
      success: p,
      rejection: invalid,
      refusals: %{
        "unique_metric_key" => %{p | definition: a.definition},
        "valid_metric_definition" => invalid,
        "permitted_metric_scope" => %{p | definition: %{p.definition | read_scope: "everyone"}}
      }
    }
  end

  def requests("revise_metric", _) do
    a = metric_seed(%{})
    p = Map.put(a, :expected_revision, 1)
    stale = %{p | expected_revision: 2}

    %{
      success: p,
      rejection: stale,
      refusals: %{
        "immutable_metric_identity" => %{p | definition: %{p.definition | key: "another"}},
        "current_metric_revision" => stale,
        "compatible_metric_revision" => %{p | definition: %{p.definition | output_type: "number"}}
      }
    }
  end

  def requests("activate_manual_metric", token) do
    p = activation(metric_seed(%{}), 1, 1)
    formula = activation(metric_seed(%{mode: "formula"}), 1, 1)
    a = enabled_metric(%{})
    publish_metric(token, a)

    metric_command("revise_metric", %{
      metric_id: a.metric_id,
      expected_revision: 3,
      definition: %{a.definition | surfaces: ["detail"]}
    })

    %{
      success: p,
      rejection: formula,
      refusals: %{
        "manual_metric_only" => formula,
        "resolved_metric_dependencies" => activation(a, 4, 2)
      }
    }
  end

  def requests("set_metric_enabled", _) do
    a = metric_seed(%{})
    metric_command("activate_manual_metric", activation(a, 1, 1))
    invalid = switch(metric_seed(%{}), 1)

    %{
      success: switch(a, 2),
      rejection: invalid,
      refusals: %{"activatable_metric_version" => invalid}
    }
  end

  def requests("restore_metric_version", _) do
    a = enabled_metric(%{})
    metric_command("revise_metric", Map.put(a, :expected_revision, 3))
    metric_command("activate_manual_metric", activation(a, 4, 2))
    p = %{metric_id: a.metric_id, expected_revision: 5, source_version: 1}
    invalid = %{p | source_version: 2}
    %{success: p, rejection: invalid, refusals: %{"restorable_metric_version" => invalid}}
  end

  def requests("list_metrics", _) do
    enabled_metric(%{})
    metric_seed(%{record_kind: "opportunity"})
    rows = for _ <- 1..2, do: metric_expected(enabled_metric(%{record_kind: "opportunity"}))

    %{
      success: %{record_kind: "opportunity", page: 1, page_size: 50},
      expected: rows,
      read_grants: ~w(crm.list_opportunities crm.find_opportunity)
    }
  end

  def requests("find_metric", _) do
    a = enabled_metric(%{})

    %{
      success: %{metric_id: a.metric_id, version: 1},
      expected: metric_expected(a),
      read_grants: ~w(crm.list_companies crm.find_company)
    }
  end

  def requests("metric_dependencies", token) do
    a = enabled_metric(%{})
    publish_metric(token, a)

    %{
      success: %{metric_id: a.metric_id},
      expected: %{"metric_id" => a.metric_id, "status" => "blocked"}
    }
  end

  @value ~s|{"type":"single_choice","value":"option_1"}|
  for {kind, create_action, plural} <- [
        {"company", "add_company", "companies"},
        {"person", "add_person", "people"},
        {"opportunity", "create_opportunity", "opportunities"}
      ] do
    for {op, name} <- [
          set: "set_#{kind}_custom_value",
          clear: "clear_#{kind}_custom_value",
          current: "list_#{kind}_custom_values",
          history: "#{kind}_custom_value_history"
        ] do
      def requests(unquote(name), token) do
        value_request(token, unquote(kind), unquote(create_action), unquote(plural), unquote(op))
      end
    end
  end

  def requests("add_industry", _) do
    seed_industries(999)
    %{success: industry(1000, %{name: "Industry 1000"}), rejection: %{}}
  end

  def requests(name, token)
      when name in ~w(rename_industry move_industry archive_industry restore_industry) do
    %{"version" => version, "industries" => nodes} = industry_tree(token)
    ids = Map.new(nodes, &{&1["name"], &1["industry_id"]})

    fields =
      case name do
        "rename_industry" ->
          %{industry_id: Map.fetch!(ids, "Industry 5"), name: "Manufacturing"}

        "move_industry" ->
          %{industry_id: Map.fetch!(ids, "Industry 3"), parent_id: Map.fetch!(ids, "Industry 4")}

        "archive_industry" ->
          %{industry_id: Map.fetch!(ids, "Industry 2")}

        "restore_industry" ->
          %{industry_id: Map.fetch!(ids, "Industry 1")}
      end

    %{success: industry(version, fields), rejection: %{}}
  end

  def requests("get_industry_tree", _) do
    %{success: %{}, expected: %{"tree_id" => "directory", "version" => 1005}}
  end

  @spec refusal(String.t(), String.t(), String.t()) :: map()
  def refusal(name, rule, _) when name in ~w(save_metric_formula activate_metric_formula) do
    {p, f} = formula_seed(rule)

    params =
      case rule do
        "formula_metric_only" ->
          p

        "valid_formula_package" ->
          save_formula(p)
          %{p | expected_revision: 2}

        "current_formula_review" ->
          %{save_formula(p) | review_digest: String.duplicate("0", 64)}

        "passing_formula_examples" ->
          save_formula(p)

        "available_formula_inputs" ->
          a = save_formula(p)
          change_field("revise", rename(f))
          a

        "permitted_formula_activation" ->
          save_formula(p)
      end

    reads =
      if rule == "permitted_formula_activation",
        do: @formula_reads -- ~w(crm.find_custom_field crm.list_company_custom_values),
        else: @formula_reads

    %{read_grants: reads, refusals: %{rule => params}}
  end

  def refusal("save_opportunity_view" = name, "opportunity_view_definition_available", token) do
    %{requests(name, token) | read_grants: @view_reads ++ ~w(crm.list_companies crm.find_company)}
  end

  def refusal("add_industry", "bounded_industry_count" = rule, _) do
    seed_industries(1000)
    %{refusals: %{rule => industry(1001, %{name: "Industry 1001"})}}
  end

  def refusal(name, rule, _)
      when name in ~w(add_industry rename_industry move_industry restore_industry) do
    token = industry_admin()
    root = seed_node(token, 0, nil)
    child = seed_node(token, 1, root)
    leaf = seed_node(token, 2, child)

    request =
      case rule do
        "canonical_industry_tree" ->
          industry(3, %{tree_id: "other", name: "Other"})

        "current_tree_version" ->
          industry(2, %{industry_id: root, name: "Old"})

        "valid_industry_name" ->
          industry(3, %{industry_id: root, name: "   "})

        "active_industry" ->
          archive_node(token, 3, child)
          industry(4, %{industry_id: child, name: "New"})

        "unique_sibling_name" ->
          archive_node(token, 3, child)
          industry(4, %{name: " INDUSTRY 2 ", parent_id: root})

        "active_industry_parent" ->
          archive_node(token, 3, child)
          industry(4, %{industry_id: leaf})

        "acyclic_industry_tree" ->
          industry(3, %{industry_id: root, parent_id: leaf})

        "bounded_industry_depth" ->
          parent = Enum.reduce(3..9, nil, fn v, id -> seed_node(token, v, id) end)
          industry(10, %{industry_id: child, parent_id: parent})

        "archived_industry" ->
          industry(3, %{industry_id: root})
      end

    %{refusals: %{rule => request}}
  end

  def refusal(name, _, token), do: requests(name, token)

  defp qualification(t), do: Map.put(account(t), :expected_lifecycle_revision, 0)
  defp qualification_case(p, r), do: qualification_case(p, r, false)

  defp qualification_case(p, r, tree) do
    reads = ~w(crm.list_companies crm.find_company crm.list_company_qualifications)

    %{
      success: p,
      rejection: %{},
      refusals: r,
      read_grants: if(tree, do: ["crm.get_industry_tree" | reads], else: reads)
    }
  end

  defp qualify(t, field, p),
    do: accepted(command(t, "crm.set_company_" <> field, p, Ecto.UUID.generate()))

  defp qualification_node do
    t = industry_admin()
    v = industry_tree(t)["version"]
    add_node(t, v, nil)
    tree = industry_tree(t)
    node = Enum.find(tree["industries"], &(&1["name"] == "Industry #{v + 1}"))
    %{industry_id: node["industry_id"], expected_tree_version: tree["version"]}
  end

  defp qualification_row(p, icp, count, rev),
    do: %{
      "company_id" => p.company_id,
      "icp" => icp,
      "employee_count" => count,
      "icp_revision" => rev,
      "employee_count_revision" => rev,
      "lifecycle_revision" => 0,
      "industry_revision" => 0
    }

  defp industry_admin,
    do:
      EhosContract.Auth.Testing.credential(
        "industry-admin",
        ~w(crm.add_industry crm.archive_industry crm.get_industry_tree)
      )

  defp industry_tree(token), do: row(query(token, "crm.get_industry_tree", %{}))
  defp industry(v, fields), do: Map.merge(%{tree_id: "directory", expected_version: v}, fields)

  defp seed_industries(count) do
    token = industry_admin()
    root = seed_node(token, 0, nil)
    for v <- 1..(count - 1), do: add_node(token, v, nil)
    archive_node(token, count, root)
  end

  defp seed_node(token, v, parent) do
    add_node(token, v, parent)
    [node | _] = industry_tree(token)["industries"]
    Map.fetch!(node, "industry_id")
  end

  defp add_node(token, v, parent) do
    params = industry(v, %{name: "Industry #{v + 1}", parent_id: parent})
    accepted(command(token, "crm.add_industry", params, Ecto.UUID.generate()))
  end

  defp archive_node(token, v, id),
    do:
      accepted(
        command(
          token,
          "crm.archive_industry",
          industry(v, %{industry_id: id}),
          Ecto.UUID.generate()
        )
      )

  defp value_request(token, kind, action, plural, op) do
    field = seed_field(kind)
    key = kind <> "_id"
    id = create(token, "crm." <> action, %{}, key)
    other = create(token, "crm." <> action, %{}, key)

    base = %{
      key => id,
      "field_id" => field.field_id,
      "expected_revision" => 0,
      "expected_field_version" => 1,
      "expected_lifecycle_revision" => 0
    }

    set = Map.put(base, "value_json", @value)
    reads = ["crm.list_" <> plural, "crm.find_" <> kind, "crm.find_custom_field"]
    if op != :set, do: accepted(command(token, "crm.set_#{kind}_custom_value", set))

    if op in [:current, :history],
      do: accepted(command(token, "crm.set_#{kind}_custom_value", Map.put(set, key, other)))

    expected = %{
      key => id,
      "field_id" => field.field_id,
      "field_version" => 1,
      "revision" => 1,
      "lifecycle_revision" => 0,
      "status" => "set",
      "value_json" => @value
    }

    case op do
      :set ->
        %{
          success: set,
          rejection: %{},
          refusals: %{
            "#{kind}_custom_field_available" => Map.put(set, "field_id", Ecto.UUID.generate()),
            "#{kind}_custom_field_version_current" => Map.put(set, "expected_field_version", 2),
            "#{kind}_custom_value_revision_current" => Map.put(set, "expected_revision", 1),
            "#{kind}_custom_value_valid" =>
              Map.put(set, "value_json", ~s|{"type":"single_choice","value":null}|)
          }
        }

      :clear ->
        %{
          success: Map.put(base, "expected_revision", 1),
          rejection: %{},
          refusals: %{"#{kind}_custom_value_present" => Map.put(base, key, other)}
        }

      :current ->
        %{
          success: %{field_id: field.field_id, record_ids: id},
          expected: [Map.put(expected, "value_field_version", 1)],
          read_grants: reads
        }

      :history ->
        %{
          success: %{key => id, "field_id" => field.field_id, "cursor" => "start", "limit" => 10},
          expected: [expected],
          read_grants: ["crm.list_#{kind}_custom_values" | reads]
        }
    end
  end

  defp formula_seed(rule) do
    f = %{field_input("company") | field_type: "number", constraints: "{}"}
    change_field("define", f)

    overrides =
      case rule do
        "formula_metric_only" -> %{}
        "permitted_formula_activation" -> %{mode: "formula", key: "abv", abbreviation: "ABV"}
        _ -> %{mode: "formula"}
      end

    m = metric_seed(overrides)

    expr =
      Jason.encode!(%{
        format: "v1",
        root: %{op: "*", args: [%{unit: "EUR/month", value: "20000000000"}, %{ref: "months"}]}
      })

    total = if rule == "passing_formula_examples", do: "1", else: "60000000000"

    json =
      Jason.encode!(%{
        format: "v1",
        evaluator: 1,
        expression_version: 1,
        expression: expr,
        unit: "EUR",
        parameters: %{},
        bindings: %{months: %{field_id: f.field_id, version: 1, unit: "month"}},
        cases: [
          %{date: "2026-03-01", inputs: %{months: "3"}, expected: total},
          %{date: "2026-03-01", inputs: %{months: "0"}, expected: "0"}
        ]
      })

    bytes =
      if rule == "permitted_formula_activation",
        do: Crm.Metrics.Package.template("abv"),
        else: json

    {%{metric_id: m.metric_id, expected_revision: 1, version: 1, formula_json: bytes}, f}
  end

  defp save_formula(p) do
    token =
      EhosContract.Auth.Testing.credential("manager", ["crm.save_metric_formula" | @formula_reads])

    accepted(command(token, "crm.save_metric_formula", p, Ecto.UUID.generate()))

    Map.put(
      activation(p, 2, 1),
      :review_digest,
      Base.encode16(:crypto.hash(:sha256, p.formula_json), case: :lower)
    )
  end

  defp metric_expected(a),
    do: %{
      "metric_id" => a.metric_id,
      "version" => 1,
      "enabled" => true,
      "active_version" => 1,
      "revision" => 3,
      "effective_date" => "2026-12-01"
    }

  defp metric_input(overrides) do
    id = Ecto.UUID.generate()

    d = %{
      key: "bookings_" <> String.replace(id, "-", ""),
      name: "Bookings",
      abbreviation: "BKG",
      meaning: "Confirmed orders",
      record_kind: "company",
      output_type: "money",
      aggregation: "sum",
      mode: "manual",
      read_scope: "explicit_grants",
      surfaces: ["table", "detail"]
    }

    %{metric_id: id, definition: Map.merge(d, overrides)}
  end

  defp metric_seed(overrides) do
    p = metric_input(overrides)
    token = EhosContract.Auth.Testing.credential("metric-manager", ["crm.define_metric"])
    id = create(token, "crm.define_metric", p, "metric_id")
    %{p | metric_id: id}
  end

  defp activation(a, r, v),
    do: %{
      metric_id: a.metric_id,
      expected_revision: r,
      version: v,
      confirmed: true,
      effective_date: "2026-12-01"
    }

  defp switch(a, r), do: %{metric_id: a.metric_id, expected_revision: r, enabled: true}

  defp metric_command(name, p) do
    action = "crm." <> name
    token = EhosContract.Auth.Testing.credential("metric-manager", [action])
    accepted(command(token, action, p, Ecto.UUID.generate()))
  end

  defp enabled_metric(overrides) do
    a = metric_seed(overrides)
    metric_command("activate_manual_metric", activation(a, 1, 1))
    metric_command("set_metric_enabled", switch(a, 2))
    a
  end

  defp publish_metric(token, a) do
    json =
      Jason.encode!(%{
        "version" => 1,
        "columns" => ["name", "metric:" <> a.metric_id],
        "sort" => "name",
        "dir" => "asc",
        "filter" => nil
      })

    id =
      create(
        token,
        "crm.publish_workspace_view",
        %{kind: "company", definition: json},
        "workspace_view_id"
      )

    %{"definition" => ^json} =
      row(query(token, "crm.find_workspace_view", %{workspace_view_id: id}))
  end

  defp choices(n),
    do: Jason.encode!(%{options: for(i <- 1..n, do: %{id: "option_#{i}", label: "Group #{i}"})})

  defp field_input(kind) do
    id = Ecto.UUID.generate()

    %{
      field_id: id,
      record_kind: kind,
      key: "group_" <> String.replace(id, "-", ""),
      name: "Group " <> id,
      field_type: "single_choice",
      constraints: choices(3),
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants"
    }
  end

  defp seed_field(kind) do
    p = field_input(kind)
    token = EhosContract.Auth.Testing.credential("field-manager", ["crm.define_custom_field"])
    id = create(token, "crm.define_custom_field", p, "field_id")
    %{p | field_id: id}
  end

  defp archive(a), do: %{field_id: a.field_id, expected_version: 1}

  defp rename(a),
    do:
      Map.merge(archive(a), %{
        name: "New " <> a.name,
        constraints: a.constraints,
        read_scope: a.read_scope,
        edit_scope: a.edit_scope
      })

  defp change_field(op, params) do
    action = "crm." <> op <> "_custom_field"
    token = EhosContract.Auth.Testing.credential("field-manager", [action])
    accepted(command(token, action, params, Ecto.UUID.generate()))
  end

  defp expected_field(a),
    do: %{
      "field_id" => a.field_id,
      "name" => a.name,
      "key" => a.key,
      "record_kind" => a.record_kind,
      "field_type" => a.field_type,
      "version" => 1,
      "status" => "active",
      "constraints" => a.constraints
    }

  defp reference(token, a) do
    definition =
      Jason.encode!(%{
        "version" => 1,
        "columns" => ["name", "custom:" <> a.field_id],
        "sort" => "name",
        "dir" => "asc",
        "filter" => nil
      })

    id =
      create(
        token,
        "crm.publish_workspace_view",
        %{kind: a.record_kind, definition: definition},
        "workspace_view_id"
      )

    %{"definition" => ^definition, "workspace_view_id" => ^id} =
      row(query(token, "crm.find_workspace_view", %{workspace_view_id: id}))
  end

  defp account(token),
    do: %{company_id: create(token, "crm.add_company", %{}, "company_id"), expected_revision: 0}

  defp expected_view(id, pub) do
    import Ecto.Query

    at =
      Crm.Repo.one!(
        from e in EhosContract.Event,
          where: fragment("?->>'workspace_view_id' = ?", e.payload, ^id),
          select: e.occurred_at
      )

    %{
      "workspace_view_id" => id,
      "revision" => 1,
      "author_id" => "declaration-member",
      "kind" => pub.kind,
      "definition" => pub.definition,
      "changed_at" => DateTime.to_iso8601(at)
    }
  end

  defp published(token),
    do: %{
      workspace_view_id:
        create(token, "crm.publish_workspace_view", @publication, "workspace_view_id"),
      expected_revision: 1
    }

  defp revision(params), do: Map.put(params, :definition, String.replace(@company, "asc", "desc"))

  defp person(token), do: %{person_id: create(token, "crm.add_person", %{}, "person_id")}

  defp claimed(token, subject) do
    params = person(token)
    owner = EhosContract.Auth.Testing.credential(subject, ["crm.claim_person_ownership"])
    accepted(command(owner, "crm.claim_person_ownership", params))
    params
  end

  defp employee(token) do
    company = create(token, "crm.add_company", %{name: "Example"}, "company_id")
    person = create(token, "crm.add_person", %{company_id: company}, "person_id")
    {company, person}
  end

  defp selection(token, company, person) do
    params = %{company_id: company, candidate_id: person}
    %{company_id: company, person_id: person, expected_revision: revision(token, params)}
  end

  defp clear(token, company),
    do: %{company_id: company, expected_revision: revision(token, %{company_id: company})}

  defp revision(token, params),
    do: row(query(token, "crm.find_company_main_contact", params))["revision"]

  defp booking_directory,
    do: ~w(crm.list_companies crm.find_company crm.list_opportunities crm.find_opportunity)

  defp booking_reads,
    do: booking_directory() ++ ~w(crm.find_booking crm.find_booking_day_benchmark)

  defp booking_order(token) do
    id = account(token).company_id
    opportunity = create(token, "crm.create_opportunity", %{company_id: id}, "opportunity_id")

    line = %{
      line_id: "p",
      kind: "fixed_project",
      basis: "monthly",
      term: "fixed",
      months: 4,
      amount_micros: 20_000_000_000,
      currency_code: "PLN",
      starts_on: "2026-11-01"
    }

    %{
      booking_id: Ecto.UUID.generate(),
      company_id: id,
      opportunity_id: opportunity,
      expected_revision: 0,
      expected_company_version: 1,
      expected_opportunity_version: 1,
      confirmed: true,
      effective_date: "2026-10-28",
      lines_json: Jason.encode!(%{format: 1, lines: [line]})
    }
  end

  defp booking_confirmed(token) do
    p = booking_order(token)
    accepted(command(token, "crm.confirm_booking", p, Ecto.UUID.generate()))
    p
  end

  defp booking_correction(p),
    do:
      Map.merge(p, %{
        expected_revision: 1,
        expected_prior_company_version: 1,
        expected_prior_opportunity_version: 1,
        reason: "terms"
      })

  defp booking_withdrawal(p),
    do:
      p
      |> Map.drop([:effective_date, :lines_json])
      |> Map.merge(%{expected_revision: 1, reason: "cancelled"})
end
