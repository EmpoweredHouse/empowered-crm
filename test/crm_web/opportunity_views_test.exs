defmodule CrmWeb.OpportunityViewsTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing
  alias Crm.Repo
  @save "crm.save_opportunity_view"
  @edit "crm.revise_opportunity_view"
  @list "crm.list_opportunity_views"
  @resolve "crm.resolve_opportunity_view"
  @filter ~s|{"stages":["proposal"]}|
  @page %{page: 1, page_size: 20}

  test "seeded views require credentials, unrestricted grants and current visibility before paging" do
    a = member("anna")
    b = member("ben")
    create(a, @save, %{definition: @filter}, "opportunity_view_id")
    id = create(a, @save, %{definition: @filter, shared: true}, "opportunity_view_id")
    p = %{opportunity_view_id: id}
    assert [%{"opportunity_view_id" => ^id}] = rows(query(b, @list, %{@page | page_size: 1}))

    for {op, input} <- [{@list, @page}, {@resolve, p}] do
      assert get(build_conn(), "/api/queries/" <> op, input).status == 401
      grants = [op, "crm.list_opportunities", "crm.find_opportunity"]

      for grant <- grants do
        assert query(Testing.credential("ben", grants -- [grant]), op, input).status == 403

        assert query(
                 Testing.credential("ben", grants, %{grant => %{"opportunity_id" => ["only"]}}),
                 op,
                 input
               ).status == 403
      end
    end

    assert %{
             "revision" => 1,
             "definition" => @filter,
             "opportunity_ids" => [],
             "resolved_at" => at
           } = row(query(b, @resolve, p))

    assert {:ok, _, 0} = DateTime.from_iso8601(at)
    deal = create(a, "crm.create_opportunity", %{stage: "proposal"}, "opportunity_id")
    assert %{"opportunity_ids" => [^deal]} = row(query(b, @resolve, p))
    accepted(command(a, "crm.delete_opportunity", %{opportunity_id: deal}, Ecto.UUID.generate()))
    assert %{"opportunity_ids" => []} = row(query(b, @resolve, p))
    edit = Map.merge(p, %{expected_revision: 1, shared: false, definition: @filter})

    assert %{"rejected" => "opportunity_view_author_only"} =
             json_response(command(b, @edit, edit, Ecto.UUID.generate()), 422)

    key = Ecto.UUID.generate()
    accepted(command(a, @edit, edit, key))
    assert %{"duplicate" => true} = json_response(command(a, @edit, edit, key), 200)

    assert %{"rejected" => "opportunity_view_revision_current"} =
             json_response(command(a, @edit, edit, Ecto.UUID.generate()), 422)

    assert row(query(b, @resolve, p)) == nil
    assert %{"revision" => 2} = row(query(a, @resolve, p))
  end

  test "company access is required on both sides of replacement and after a lost response" do
    a = member("anna")
    company = create(a, "crm.add_company", %{}, "company_id")
    key = Ecto.UUID.generate()

    input = %{
      definition: Crm.OpportunityViews.Definition.encode(["proposal"], company),
      shared: true
    }

    %{"identity" => %{"opportunity_view_id" => id}} =
      json_response(command(a, @save, input, key), 200)

    p = %{opportunity_view_id: id}
    assert command(a, @save, %{input | shared: false}, key).status == 409

    for grant <- ~w(crm.list_companies crm.find_company) do
      limited = Testing.credential("anna", CrmWeb.LiveCase.without([grant]))
      assert command(limited, @save, input, key).status == 403
      assert query(limited, @resolve, p).status == 403
      assert rows(query(limited, @list, @page)) == []

      assert command(
               limited,
               @edit,
               Map.merge(p, %{expected_revision: 1, shared: false, definition: @filter}),
               Ecto.UUID.generate()
             ).status == 403
    end

    accepted(command(a, "crm.delete_company", %{company_id: company}, Ecto.UUID.generate()))
    assert row(query(a, @resolve, p)) == nil
    assert command(a, @save, input, key).status == 409

    assert %{"rejected" => "opportunity_view_definition_available"} =
             json_response(command(a, @save, input, Ecto.UUID.generate()), 422)
  end

  test "a retired stage cannot turn into evidence of an empty pipeline" do
    a = member("anna")
    id = create(a, @save, %{definition: @filter, shared: true}, "opportunity_view_id")
    record = Repo.one!(EhosContract.Event)
    refute inspect(record.payload) =~ "proposal"
    event = EhosContract.Consumer.decode!(record)
    # Model replay from a domain version with a stage that no longer exists.
    :ok =
      Crm.OpportunityViews.opportunity_view_saved(%{event | definition: ~s|{"stages":["won"]}|})

    assert row(query(a, @resolve, %{opportunity_view_id: id})) == nil
    assert rows(query(a, @list, @page)) == []

    assert %{"rejected" => "opportunity_view_definition_safe"} =
             json_response(
               command(a, @save, %{definition: ~s|{"stages":["won"]}|}, Ecto.UUID.generate()),
               422
             )
  end

  test "a company-specific view does not consume a page for a colleague without company reads" do
    a = member("anna")
    company = create(a, "crm.add_company", %{}, "company_id")
    json = Crm.OpportunityViews.Definition.encode(["proposal"], company)
    create(a, @save, %{definition: json, shared: true}, "opportunity_view_id")

    ids =
      for _ <- 1..2,
          do: create(a, @save, %{definition: @filter, shared: true}, "opportunity_view_id")

    b = Testing.credential("ben", CrmWeb.LiveCase.without(["crm.find_company"]))

    pages =
      for n <- 1..2 do
        [%{"opportunity_view_id" => id}] = rows(query(b, @list, %{page: n, page_size: 1}))
        id
      end

    assert pages == Enum.sort(ids)
    assert rows(query(b, @list, %{page: 3, page_size: 1})) == []
    assert query(b, @list, %{page: 1, page_size: 101}).status == 422
  end

  test "a company projection outage withholds the list only when company reads are needed" do
    anna = member("anna")
    company = create(anna, "crm.add_company", %{}, "company_id")
    json = Crm.OpportunityViews.Definition.encode(["proposal"], company)
    id = create(anna, @save, %{definition: json, shared: true}, "opportunity_view_id")
    key = "crm.companies:read_model:companies"

    Repo.insert!(
      %EhosContract.SubscriptionRecord{
        name: key,
        kind: "read_model",
        mode: "inline",
        version: "1",
        status: "rebuilding"
      },
      on_conflict: [set: [status: "rebuilding"]],
      conflict_target: :name
    )

    assert json_response(query(anna, @list, @page), 503) == %{"error" => "views_unavailable"}
    limited = Testing.credential("ben", CrmWeb.LiveCase.without(["crm.find_company"]))
    assert rows(query(limited, @list, @page)) == []

    Repo.get!(EhosContract.SubscriptionRecord, key)
    |> Ecto.Changeset.change(status: "running")
    |> Repo.update!()

    assert [%{"opportunity_view_id" => ^id}] = rows(query(anna, @list, @page))
  end

  test "replay never restores erased filters" do
    id =
      create(member("anna"), @save, %{definition: @filter, shared: true}, "opportunity_view_id")

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "anna",
               actor: EhosContract.Actor.system(:mail_sync)
             )

    key = "crm.opportunity_views:read_model:opportunity_views"
    EhosContract.Subscription.register!(Repo)
    assert :ok = EhosContract.Subscription.rebuild(Repo, key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    assert Repo.aggregate("opportunity_views", :count) == 0
    assert row(query(member("ben"), @resolve, %{opportunity_view_id: id})) == nil
  end
end
