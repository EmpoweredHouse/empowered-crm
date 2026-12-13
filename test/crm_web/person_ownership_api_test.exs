defmodule CrmWeb.PersonOwnershipApiTest do
  use CrmWeb.ApiCase
  alias Crm.Repo
  alias EhosContract.Auth.Testing

  @claim "crm.claim_person_ownership"
  @release "crm.release_person_ownership"
  @find "crm.find_person_ownership"
  @key "crm.people:read_model:person_ownership"

  setup do
    token = member("anna")
    company = create(token, "crm.add_company", %{account_owner_id: "sam"}, "company_id")
    id = create(token, "crm.add_person", %{company_id: company}, "person_id")
    %{token: token, company: company, params: %{person_id: id}}
  end

  test "only unrestricted actions work, including retries after revocation", %{params: params} do
    for {action, grants} <- [
          {@claim, [@claim]},
          {@find, [@find, "crm.find_person"]},
          {@release, [@release]}
        ] do
      key = Ecto.UUID.generate()
      token = Testing.credential("anna", grants)
      before_count = count()
      result = call(token, action, params, key)
      assert result.status == 200
      if action == @find, do: assert(row(result)["owner_id"] == "anna")
      assert count() == before_count + if(action == @find, do: 0, else: 1)
      after_count = count()

      for grant <- grants,
          denied <- [
            Testing.credential("anna", grants -- [grant]),
            Testing.credential("anna", grants, %{grant => %{}}),
            Testing.credential("anna", grants, %{grant => %{"person_id" => [params.person_id]}})
          ],
          attempt <- [key, Ecto.UUID.generate()] do
        assert call(denied, action, params, attempt).status == 403
        assert count() == after_count
      end

      assert call(token, action, params, key).status == 200
      assert count() == after_count
    end
  end

  test "caller fields cannot assign another member or bypass the locked decision", ctx do
    before_count = count()

    for {action, predicate} <- [{@claim, :person_unowned}, {@release, :owns_person}] do
      for input <- [
            %{},
            Map.put(ctx.params, predicate, true),
            Map.put(ctx.params, :owner_id, "sam")
          ] do
        assert command(ctx.token, action, input).status == 422
      end

      assert {:error, "not_allowed"} = Crm.Workflows.Calls.command(action, %{}, "key")
    end

    assert {:error, "not_allowed"} = Crm.Workflows.Calls.query(@find, %{})
    assert count() == before_count
    reject(ctx.token, @release, ctx.params, "only_the_person_owner")
    accept(ctx, @claim)

    for token <- [ctx.token, member("sam")] do
      reject(token, @claim, ctx.params, "only_an_unowned_person")
    end

    reject(member("sam"), @release, ctx.params, "only_the_person_owner")
    assert owner(ctx) == "anna"
    accept(ctx, @release)
    assert owner(ctx) == nil
    accepted(command(member("sam"), @claim, ctx.params))
    assert owner(ctx) == "sam"
  end

  test "assignment leaves the company, main contact, opportunity and person reads alone", ctx do
    person = ctx.params.person_id
    company = ctx.company
    candidate = %{company_id: company, candidate_id: person}
    contact = fn -> row(query(ctx.token, "crm.find_company_main_contact", candidate)) end

    accepted(
      command(ctx.token, "crm.select_main_contact", %{
        company_id: company,
        person_id: person,
        expected_revision: contact.()["revision"]
      })
    )

    deal =
      create(
        ctx.token,
        "crm.create_opportunity",
        %{name: "Renewal", company_id: company, point_of_contact_id: person, owner_id: "lee"},
        "opportunity_id"
      )

    reads = fn ->
      {row(query(ctx.token, "crm.find_company", %{company_id: company})), contact.(),
       row(query(ctx.token, "crm.find_opportunity", %{opportunity_id: deal})),
       row(query(ctx.token, "crm.find_person", ctx.params))}
    end

    assert {%{"account_owner_id" => "sam"}, %{"person_id" => ^person}, %{"owner_id" => "lee"}, _} =
             original = reads.()

    assert owner(ctx) == nil

    for action <- [@claim, @release] do
      accept(ctx, action)
      assert reads.() == original
    end
  end

  test "ownership survives edits, moves and trash until destruction", ctx do
    accept(ctx, @claim)
    accepted(command(ctx.token, "crm.edit_person", Map.put(ctx.params, :job_title, "Lead")))
    other = create(ctx.token, "crm.add_company", %{}, "company_id")

    accepted(
      command(ctx.token, "crm.move_person_to_company", Map.put(ctx.params, :company_id, other))
    )

    accept(ctx, "crm.delete_person")
    assert owner(ctx) == "anna"

    for action <- [@claim, @release],
        do: reject(ctx.token, action, ctx.params, "only_an_active_person")

    accept(ctx, "crm.restore_person")
    assert owner(ctx) == "anna"
    accept(ctx, "crm.delete_person")
    accept(ctx, "crm.destroy_person")
    assert ownership(ctx) == nil
    rebuild()
    assert ownership(ctx) == nil
  end

  test "missing and rebuilding projections hide rows and refuse both commands", ctx do
    accept(ctx, @claim)
    :ok = Crm.People.PersonOwnership.reset()
    unavailable(ctx)
    rebuild()
    assert owner(ctx) == "anna"
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)

    assert {:applied, 2} =
             EhosContract.Subscription.step(Repo, EhosContract.Implementations.consumer(@key))

    assert Repo.get!(EhosContract.SubscriptionRecord, @key).status == "rebuilding"
    unavailable(ctx)
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
    assert owner(ctx) == "anna"
  end

  defp unavailable(ctx) do
    assert ownership(ctx) == nil
    reject(ctx.token, @claim, ctx.params, "only_an_unowned_person")
    reject(ctx.token, @release, ctx.params, "only_the_person_owner")
  end

  defp rebuild do
    EhosContract.Subscription.register!(Repo)
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
  end

  defp reject(token, action, params, rule) do
    before_count = count()
    assert %{"rejected" => ^rule} = json_response(command(token, action, params), 422)
    assert count() == before_count
  end

  defp count, do: Repo.aggregate(EhosContract.Event, :count)
  defp call(token, @find, params, _), do: query(token, @find, params)
  defp call(token, action, params, key), do: command(token, action, params, key)
  defp accept(ctx, action), do: accepted(command(ctx.token, action, ctx.params))
  defp ownership(ctx), do: row(query(ctx.token, @find, ctx.params))
  defp owner(ctx), do: Map.fetch!(ownership(ctx), "owner_id")
end
