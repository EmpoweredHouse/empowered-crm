defmodule Crm.DeclarationFixtures do
  @moduledoc "Credentialed examples for the mixed declaration gate."
  import CrmWeb.ApiCase

  @spec requests(String.t(), String.t()) :: map()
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
end
