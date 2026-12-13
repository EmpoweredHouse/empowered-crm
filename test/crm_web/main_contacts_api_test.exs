defmodule CrmWeb.MainContactsApiTest do
  use CrmWeb.ApiCase
  alias Crm.Repo
  alias EhosContract.Auth.Testing

  @reads ~w(crm.list_companies crm.find_company crm.list_people crm.find_person)
  @select "crm.select_main_contact"
  @clear "crm.clear_main_contact"
  @find "crm.find_company_main_contact"
  @key "crm.companies:read_model:company_main_contacts"

  setup do
    token = member("anna")

    company =
      create(token, "crm.add_company", %{name: "Example", account_owner_id: "sam"}, "company_id")

    person = create(token, "crm.add_person", %{company_id: company}, "person_id")
    %{token: token, company: company, person: person}
  end

  test "each action and each directory grant is checked even before returning a duplicate", ctx do
    for action <- [@find, @select, @clear] do
      params = request(ctx, action)
      grants = [action | @reads]
      token = Testing.credential("anna", grants)
      key = Ecto.UUID.generate()
      before_count = count()
      assert call(token, action, params, key).status == 200
      assert count() == before_count + if(action == @find, do: 0, else: 1)
      after_count = count()

      for grant <- grants,
          denied <- [
            Testing.credential("anna", grants -- [grant]),
            Testing.credential("anna", grants, %{grant => %{}}),
            Testing.credential("anna", grants, %{grant => scope(ctx, grant)})
          ],
          attempt <- [Ecto.UUID.generate(), key] do
        assert call(denied, action, params, attempt).status == 403
        assert count() == after_count
      end

      assert call(token, action, params, key).status == 200
      assert count() == after_count
    end
  end

  test "missing credentials, malformed input and invented host facts append nothing", ctx do
    move(ctx, nil)
    before_count = count()
    assert get(build_conn(), "/api/queries/#{@find}").status == 401
    assert query(ctx.token, @find, %{}).status == 422

    for action <- [@select, @clear] do
      conn = put_req_header(build_conn(), "content-type", "application/json")
      assert post(conn, "/api/commands/#{action}", "{}").status == 401
      params = request(ctx, action)

      for field <- Map.keys(params) do
        assert command(ctx.token, action, Map.delete(params, field)).status == 422
      end

      field = if action == @select, do: :eligible_employee, else: :contact_present
      forged = params |> Map.put(field, true) |> Map.put(:revision_current, true)
      assert command(ctx.token, action, Map.put(params, field, true)).status == 422
      assert command(ctx.token, action, %{forged | expected_revision: "old"}).status == 422
    end

    assert count() == before_count
  end

  test "the revision is opaque, specific to the candidate and changes on replacement and clear",
       ctx do
    other = create(ctx.token, "crm.add_person", %{company_id: ctx.company}, "person_id")
    first = request(ctx, @select)
    second = request(%{ctx | person: other}, @select)
    assert {:ok, <<_::256>>} = Base.url_decode64(first.expected_revision, padding: false)
    reject(ctx, @clear, request(ctx, @clear), "main_contact_is_present")
    reject(ctx, @select, %{first | person_id: other}, "main_contact_revision_is_current")
    accept(ctx, @select, first)
    clear = request(ctx, @clear)
    reject(ctx, @select, second, "main_contact_revision_is_current")
    accept(ctx, @select, request(%{ctx | person: other}, @select))
    reject(ctx, @clear, clear, "main_contact_revision_is_current")
    assert contact(ctx)["person_id"] == other
    accept(ctx, @clear, request(ctx, @clear))
    assert contact(ctx)["person_id"] == nil
    reject(ctx, @select, first, "main_contact_revision_is_current")
  end

  test "moving away and back invalidates an unselected candidate, including after ordered replay",
       ctx do
    first = request(ctx, @select)
    move(ctx, nil)
    reject(ctx, @select, request(ctx, @select), "main_contact_is_active_employee")
    move(ctx, ctx.company)
    rebuild()
    assert contact(ctx)["person_id"] == nil
    reject(ctx, @select, first, "main_contact_revision_is_current")
    accept(ctx, @select, request(ctx, @select))
    selected = contact(ctx)
    rebuild()
    assert selected == contact(ctx)
    assert selected["person_id"] == ctx.person
    other = create(ctx.token, "crm.add_company", %{}, "company_id")
    move(ctx, other)
    move(ctx, ctx.company)
    rebuild()
    assert contact(ctx)["person_id"] == nil
    accept(ctx, @select, request(ctx, @select))
    move(ctx, nil)
    assert contact(ctx)["person_id"] == nil
  end

  for kind <- [:person, :company] do
    @tag kind: kind
    test "trashing, restoring and destroying the #{kind} cannot resurrect a selection", ctx do
      params =
        if ctx.kind == :company, do: %{company_id: ctx.company}, else: %{person_id: ctx.person}

      accept(ctx, @select, request(ctx, @select))
      stale = request(ctx, @select)
      accept(ctx, "crm.delete_#{ctx.kind}", params)

      if ctx.kind == :company do
        assert contact(ctx) == nil
        reject(ctx, @select, stale, "only_an_active_company")
      else
        assert contact(ctx)["person_id"] == nil
        reject(ctx, @select, request(ctx, @select), "main_contact_is_active_employee")
      end

      accept(ctx, "crm.restore_#{ctx.kind}", params)
      assert contact(ctx)["person_id"] == nil
      reject(ctx, @select, stale, "main_contact_revision_is_current")
      accept(ctx, @select, request(ctx, @select))
      accept(ctx, "crm.delete_#{ctx.kind}", params)
      accept(ctx, "crm.destroy_#{ctx.kind}", params)
      rebuild()

      if ctx.kind == :company do
        assert contact(ctx) == nil

        assert row(query(ctx.token, "crm.find_person", %{person_id: ctx.person}))["company_id"] ==
                 nil
      else
        assert contact(ctx)["person_id"] == nil
        reject(ctx, @select, request(ctx, @select), "main_contact_is_active_employee")
      end
    end
  end

  test "a partial replay hides the selection and cannot authorize a stale write", ctx do
    select = request(ctx, @select)
    EhosContract.Subscription.register!(Repo)
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert nil == contact(ctx)
    reject(ctx, @select, select, "main_contact_revision_is_current")
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
    assert select == request(ctx, @select)
  end

  test "restoring either record invalidates an unselected candidate revision", ctx do
    for {kind, params} <- [
          {"person", %{person_id: ctx.person}},
          {"company", %{company_id: ctx.company}}
        ] do
      stale = request(ctx, @select)
      accept(ctx, "crm.delete_#{kind}", params)
      accept(ctx, "crm.restore_#{kind}", params)
      reject(ctx, @select, stale, "main_contact_revision_is_current")
    end
  end

  test "selection leaves legacy company and deal reads unchanged", ctx do
    id =
      create(
        ctx.token,
        "crm.create_opportunity",
        %{name: "Renewal", company_id: ctx.company},
        "opportunity_id"
      )

    reads = fn ->
      [
        row(query(ctx.token, "crm.find_opportunity", %{opportunity_id: id})),
        row(query(ctx.token, "crm.find_company", %{company_id: ctx.company})),
        rows(query(ctx.token, "crm.list_companies", %{}))
      ]
    end

    assert {:error, "not_allowed"} =
             Crm.Workflows.Calls.query(@find, %{"company_id" => ctx.company})

    assert {:ok, [_]} =
             workflow =
             Crm.Workflows.Calls.query("crm.find_company", %{"company_id" => ctx.company})

    before_rows = reads.()
    accept(ctx, @select, request(ctx, @select))
    assert reads.() == before_rows

    assert workflow ==
             Crm.Workflows.Calls.query("crm.find_company", %{"company_id" => ctx.company})
  end

  defp rebuild do
    EhosContract.Subscription.register!(Repo)
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
  end

  defp move(ctx, company),
    do: accept(ctx, "crm.move_person_to_company", %{person_id: ctx.person, company_id: company})

  defp accept(ctx, action, params), do: accepted(command(ctx.token, action, params))

  defp reject(ctx, action, params, reason) do
    before_count = count()
    assert %{"rejected" => ^reason} = json_response(command(ctx.token, action, params), 422)
    assert count() == before_count
  end

  defp scope(ctx, grant) when grant in ~w(crm.list_people crm.find_person),
    do: %{"person_id" => [ctx.person]}

  defp scope(ctx, _), do: %{"company_id" => [ctx.company]}

  defp count, do: Repo.aggregate(EhosContract.Event, :count)
  defp call(token, @find, params, _), do: query(token, @find, params)
  defp call(token, action, params, key), do: command(token, action, params, key)
  defp contact(ctx), do: row(query(ctx.token, @find, request(ctx, @find)))
  defp request(ctx, @find), do: %{company_id: ctx.company}

  defp request(ctx, @clear),
    do: %{company_id: ctx.company, expected_revision: contact(ctx)["revision"]}

  defp request(ctx, @select) do
    result = row(query(ctx.token, @find, %{company_id: ctx.company, candidate_id: ctx.person}))
    %{company_id: ctx.company, person_id: ctx.person, expected_revision: result["revision"]}
  end
end
