defmodule CrmWeb.WorkspaceViewsTest do
  use CrmWeb.ApiCase

  @definition ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
  test "only current definitions are visible across members" do
    id =
      create(
        member("anna"),
        "crm.publish_workspace_view",
        %{kind: "company", definition: @definition},
        "workspace_view_id"
      )

    params = %{workspace_view_id: id}

    assert %{"definition" => @definition, "revision" => 1} =
             row(query(member("ben"), "crm.find_workspace_view", params))

    accepted(
      command(
        member("anna"),
        "crm.withdraw_workspace_view",
        Map.put(params, :expected_revision, 1)
      )
    )

    assert nil == row(query(member("ben"), "crm.find_workspace_view", params))
  end

  alias EhosContract.Auth.Testing
  alias Crm.Repo
  @key "crm.workspace_directory_views:read_model:workspace_views"
  @publish "crm.publish_workspace_view"
  @revise "crm.revise_workspace_view"
  @withdraw "crm.withdraw_workspace_view"
  @find "crm.find_workspace_view"
  @list "crm.list_workspace_views"
  @company ~w(crm.page_companies crm.list_companies crm.find_company)
  @person ~w(crm.page_people crm.list_people crm.find_person)
  @people ~s|{"columns":["name","job"],"dir":"asc","filter":{"field":"job_title","op":"unknown"},"sort":"name","version":1}|
  @relationship ~s|{"columns":["name","company"],"dir":"asc","filter":{"field":"company_id","op":"unknown"},"sort":"company","version":1}|

  defp publish(kind, definition),
    do: %{
      workspace_view_id:
        create(
          member("anna"),
          @publish,
          %{kind: kind, definition: definition},
          "workspace_view_id"
        )
    }

  defp count, do: Repo.aggregate(EhosContract.Event, :count)

  test "all named refusals, malformed requests and missing command grants append nothing" do
    token = member("anna")

    for action <- [@publish, @revise, @withdraw] do
      fixture = Crm.DeclarationFixtures.requests(String.replace_prefix(action, "crm.", ""), token)
      before = count()
      assert post(build_conn(), "/api/commands/" <> action, fixture.success).status == 401

      assert command(
               Testing.credential("anna", []),
               action,
               fixture.success,
               Ecto.UUID.generate()
             ).status == 403

      assert command(token, action, %{}, Ecto.UUID.generate()).status == 422

      for {rule, input} <- fixture.refusals do
        assert %{"rejected" => ^rule} =
                 json_response(command(token, action, input, Ecto.UUID.generate()), 422)
      end

      assert count() == before
    end
  end

  test "independent directories and every dependency, including scoped grants" do
    for {kind, definition, reads} <- [
          {"company", @definition, @company},
          {"person", @people, @person}
        ] do
      params = publish(kind, definition)
      list = %{kind: kind, page: 1, page_size: 10}
      before = count()

      for {action, input} <- [{@find, params}, {@list, list}] do
        grants = [action | reads]
        assert get(build_conn(), "/api/queries/" <> action, input).status == 401
        assert query(Testing.credential("viewer", grants), action, input).status == 200

        for grant <- grants do
          assert query(Testing.credential("viewer", grants -- [grant]), action, input).status ==
                   403

          scoped = Testing.credential("viewer", grants, %{grant => %{"company_id" => ["only"]}})
          assert query(scoped, action, input).status == 403
        end

        for key <- Map.keys(input),
            do: assert(query(member("viewer"), action, Map.delete(input, key)).status == 422)
      end

      assert count() == before
    end
  end

  test "a hidden relationship, absence, withdrawal and erasure give identical answers" do
    plain = publish("person", @people)
    linked = publish("person", @relationship)
    other = publish("company", @definition)
    viewer = Testing.credential("ben", [@publish, @list, @find | @person])
    list = %{kind: "person", page: 1, page_size: 25}
    assert [%{"definition" => @people}] = rows(query(viewer, @list, list))
    assert %{"definition" => @people} = row(query(viewer, @find, plain))
    missing = query(viewer, @find, %{workspace_view_id: Ecto.UUID.generate()})
    assert missing.status == 403

    denied = fn params ->
      conn = query(viewer, @find, params)
      assert {conn.status, conn.resp_body} == {403, missing.resp_body}
    end

    denied.(linked)
    denied.(other)
    before = count()

    assert %{"rejected" => "workspace_view_definition_is_available"} =
             json_response(
               command(
                 viewer,
                 @publish,
                 %{kind: "person", definition: @relationship},
                 Ecto.UUID.generate()
               ),
               422
             )

    assert count() == before
    accepted(command(member("anna"), @withdraw, Map.put(plain, :expected_revision, 1)))
    denied.(plain)
    erase()
    denied.(linked)
    assert [] == rows(query(viewer, @list, list))
  end

  test "whole canonical tree is required, with no private literals or extra keys" do
    before = count()

    for bad <- [
          String.replace(@definition, "domain_name", "fake"),
          String.replace(@definition, "unknown", "eq"),
          String.replace(@definition, "{", "{\"search\":\"secret\",", global: false),
          String.replace(@definition, "\"version\":1", "\"version\":2,\"version\":1"),
          String.replace(
            @definition,
            ~s|{"field":"domain_name","op":"unknown"}|,
            ~s|{"or":[{"field":"domain_name","op":"unknown"},{"field":"name","op":"eq","value":"literal"}]}|
          )
        ] do
      assert %{"rejected" => "workspace_view_definition_is_safe"} =
               json_response(
                 command(
                   member("anna"),
                   @publish,
                   %{kind: "company", definition: bad},
                   Ecto.UUID.generate()
                 ),
                 422
               )
    end

    assert count() == before
  end

  test "encrypted projection and log survive replay until irreversible erasure" do
    params = publish("company", @definition)
    token = member("anna")

    revision =
      Map.merge(params, %{
        expected_revision: 1,
        definition: String.replace(@definition, "asc", "desc")
      })

    accepted(command(token, @revise, revision))
    before = row(query(token, @find, params))
    assert before["revision"] == 2

    for table <- ["workspace_views", "ehos_contract_events"] do
      refute inspect(Repo.query!("SELECT to_jsonb(t) FROM " <> table <> " t").rows,
               limit: :infinity
             ) =~ "domain_name"
    end

    rebuild()
    assert row(query(token, @find, params)) == before
    erase()
    rebuild()
    assert is_nil(row(query(member("ben"), @find, params)))

    assert Repo.query!("SELECT count(*) FROM workspace_views WHERE author_id = $1", ["anna"]).rows ==
             [[0]]

    before = count()

    assert command(
             token,
             @publish,
             %{kind: "company", definition: @definition},
             Ecto.UUID.generate()
           ).status == 410

    assert command(token, @revise, %{revision | expected_revision: 2}).status in [410, 422]
    assert count() == before
  end

  defp erase,
    do:
      assert(
        {:ok, :erased} =
          EhosContract.erase(:workspace_member, "anna",
            actor: EhosContract.Actor.system(:mail_sync)
          )
      )

  defp rebuild do
    EhosContract.Subscription.register!(Repo)
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
  end

  test "an ambiguous query cannot authorize one directory and execute another" do
    token = Testing.credential("reader", [@list | @company])
    before = count()

    for kinds <- ["kind=company&kind=person", "kind=person&kind=company"] do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> get("/api/queries/crm.list_workspace_views?" <> kinds <> "&page=1&page_size=10")

      assert conn.status == 422
      assert conn.query_string == ""
    end

    assert count() == before
  end

  test "broken projections hide results, allow author withdrawal and stay withdrawn on replay" do
    params = publish("company", @definition)

    Repo.query!("UPDATE workspace_views SET sealed = '{}' WHERE workspace_view_id = $1", [
      params.workspace_view_id
    ])

    assert is_nil(row(query(member("ben"), @find, params)))

    accepted(
      command(
        Testing.credential("anna", [@withdraw]),
        @withdraw,
        Map.put(params, :expected_revision, 1)
      )
    )

    rebuild()
    assert is_nil(row(query(member("ben"), @find, params)))

    missing = %{
      workspace_view_id: Ecto.UUID.generate(),
      expected_revision: 1,
      definition: @definition
    }

    before = count()
    assert command(member("anna"), @revise, missing).status in [404, 422]
    assert count() == before
  end

  test "duplicate receipts cannot confirm a changed submission" do
    actor = EhosContract.Actor.credential("anna", CrmWeb.LiveCase.member_capabilities())
    key = Ecto.UUID.generate()
    input = %{kind: "company", definition: @definition}
    assert {:ok, first} = CrmWeb.ContractCall.command(actor, @publish, input, key)
    before = count()

    assert {:ok, %{duplicate: true} = second} =
             CrmWeb.ContractCall.command(actor, @publish, input, key)

    assert first.identity == second.identity

    assert {:error, _} =
             CrmWeb.ContractCall.command(
               actor,
               @publish,
               %{input | definition: String.replace(@definition, "asc", "desc")},
               key
             )

    assert count() == before
  end

  test "viewer pagination omits hidden rows before limiting and orders by generated ID" do
    ids = for _ <- 1..3, do: publish("person", @people).workspace_view_id
    publish("person", @relationship)
    viewer = Testing.credential("ben", [@list | @person])

    pages =
      for page <- 1..3 do
        [%{"workspace_view_id" => id}] =
          rows(query(viewer, @list, %{kind: "person", page: page, page_size: 1}))

        id
      end

    assert pages == Enum.sort(ids)
    assert [] == rows(query(viewer, @list, %{kind: "person", page: 1, page_size: 101}))
  end
end
