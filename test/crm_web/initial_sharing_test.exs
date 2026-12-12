defmodule CrmWeb.InitialSharingTest do
  use CrmWeb.LiveCase
  use Oban.Testing, repo: Crm.Repo

  alias Crm.Accounts.{Providers, Tokens}
  alias Crm.Import.{Job, Run, Sync}
  alias CrmWeb.{AccountConnection, ContractCall}
  alias EhosContract.Actor

  @owner Actor.credential("member-tim", member_capabilities())
  @address "owner@example.test"
  @choices %{"target" => "new", "mail" => "subject", "calendar" => "metadata"}

  setup do
    assert Application.fetch_env!(:crm, Providers)[:req_options][:plug] == {Req.Test, Providers}
    :ok
  end

  for provider <- [:google, :microsoft] do
    @provider provider

    test "#{provider} starts both imports with the signed-in choices, ignoring callback overrides",
         %{conn: conn} do
      stub(@address)

      started =
        conn
        |> signed_in()
        |> post(
          ~p"/settings/accounts/connect",
          Map.put(@choices, "provider", to_string(@provider))
        )

      query = redirected_to(started) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert query["code_challenge_method"] == "S256"
      state = query["state"]

      finished =
        build_conn()
        |> Plug.Test.init_test_session(started.private.plug_session)
        |> get(
          ~p"/settings/accounts/callback/#{@provider}?code=test&state=#{state}&mail=share_everything&calendar=share_everything"
        )

      assert Phoenix.Flash.get(finished.assigns.flash, :info)

      assert [
               %{
                 connected_account_id: id,
                 mail_visibility: :subject,
                 calendar_visibility: :metadata,
                 mail_contact_policy: :sent,
                 calendar_contact_policy: :as_participant_and_organizer,
                 exclude_non_professional_emails: true,
                 exclude_group_emails: true,
                 exclude_private_events: false
               }
             ] = rows()

      for kind <- [:mail, :calendar] do
        assert {:ok, _} = Run.start(id, kind)
        assert_enqueued(worker: Job, args: %{connected_account_id: id, kind: to_string(kind)})
      end
    end

    test "#{provider} a tokenless account requires confirmation and keeps all other preferences" do
      id = open(@provider)

      given("crm.configure_mail", %{
        connected_account_id: id,
        visibility: :metadata,
        contact_policy: :none,
        exclude_group_emails: false,
        exclude_non_professional_emails: false
      })

      given("crm.configure_calendar", %{
        connected_account_id: id,
        visibility: :share_everything,
        contact_policy: :none,
        exclude_private_events: true
      })

      [before] = rows()

      assert {:error, _} =
               AccountConnection.begin_oauth(@owner, @provider, %{"reauthorize" => id})

      assert {:error, _} = complete(@owner, @provider, pending(@provider, @choices))
      refute Tokens.connected?(id)
      refute_enqueued(worker: Job)

      assert {:ok, :queued} =
               complete(@owner, @provider, pending(@provider, %{@choices | "target" => id}))

      assert rows() == [%{before | mail_visibility: :subject, calendar_visibility: :metadata}]
      assert Tokens.connected?(id)
    end

    test "#{provider} rejects incomplete or invalid sharing and revoked setup grants before provider I/O" do
      id = open(@provider)

      for target <- ["new", id],
          bad <- [
            Map.delete(@choices, "mail"),
            Map.delete(@choices, "calendar"),
            %{@choices | "calendar" => "subject"},
            %{@choices | "mail" => ""},
            %{@choices | "mail" => ["metadata"]}
          ] do
        assert {:error, _} =
                 AccountConnection.begin_oauth(@owner, @provider, %{bad | "target" => target})
      end

      attempt = pending(@provider, %{@choices | "target" => id})
      Req.Test.stub(Providers, fn _ -> flunk("unexpected provider request") end)

      for grant <- ~w(crm.configure_mail crm.configure_calendar crm.connect_account) do
        actor = Actor.credential(@owner.subject, without([grant]))
        assert {:error, _} = AccountConnection.begin_oauth(actor, @provider, @choices)
        assert {:error, _} = finish(actor, @provider, attempt)
      end

      refute Tokens.connected?(id)
      assert Sync.status(id) == %{}
      refute_enqueued(worker: Job)
    end

    test "#{provider} reauthorization only rotates the targeted credentials and rejects replay" do
      id = open(@provider)
      :ok = Tokens.put(id, @provider, %{access_token: "fixture"})
      other = open(@provider, "other@example.test")
      :ok = Tokens.put(other, @provider, %{access_token: "other"})
      before = rows()
      generation = Tokens.generation(id, @provider)
      untouched = Tokens.generation(other, @provider)
      assert {:ok, run} = Run.start(id, :mail)
      assert {:ok, :saved} = Sync.done(run, "cursor")

      assert {:error, _} =
               AccountConnection.begin_oauth(@owner, @provider, %{@choices | "target" => id})

      attempt = pending(@provider, %{"reauthorize" => id})

      for address <- ["other@example.test", "unknown@example.test"] do
        stub(address)
        assert {:error, _} = finish(@owner, @provider, attempt)
      end

      assert Tokens.generation(id, @provider) == generation
      refute_enqueued(worker: Job)

      actor =
        Actor.credential(@owner.subject, without(~w(crm.configure_mail crm.configure_calendar)))

      assert {:ok, :queued} = complete(actor, @provider, attempt)
      rotated = Tokens.generation(id, @provider)
      assert is_binary(rotated) and rotated != generation
      assert {:error, _} = complete(actor, @provider, attempt)
      assert Tokens.generation(id, @provider) == rotated
      assert Tokens.generation(other, @provider) == untouched
      assert rows() == before
      assert Sync.cursor(id, :mail) == "cursor"
    end
  end

  test "a stale calendar receipt rolls back the new account and its mail command" do
    other = open(:microsoft)
    attempt = pending(:google, @choices)
    key = attempt["keys"]["crm.configure_calendar"]

    assert {:ok, _} =
             ContractCall.command(
               @owner,
               "crm.configure_calendar",
               %{
                 connected_account_id: other,
                 visibility: :share_everything,
                 contact_policy: :none,
                 exclude_private_events: false
               },
               key
             )

    before = rows()
    assert {:error, _} = complete(@owner, :google, attempt)
    assert rows() == before

    assert {[], _} =
             EhosContract.Store.read_query(Crm.Repo, [
               %{types: ["crm.accounts.mail_settings_changed"], tags: []}
             ])

    refute_enqueued(worker: Job)
    assert {:ok, :queued} = complete(@owner, :google, pending(:google, @choices))
  end

  test "a member without either configuration grant can only reauthorize a live connection", %{
    conn: conn
  } do
    id = open(:google)
    :ok = Tokens.put(id, :google, %{access_token: "fixture"})

    for grant <- ~w(crm.configure_mail crm.configure_calendar) do
      {:ok, view, _} =
        live(signed_in(conn, @owner.subject, without([grant])), ~p"/settings/accounts")

      refute has_element?(view, "#connect")
      assert has_element?(view, "button[name=reauthorize][value='#{id}']")
    end
  end

  test "a fresh connection after disconnect keeps the old settings on the closed account" do
    old = open(:google)

    given("crm.configure_mail", %{
      connected_account_id: old,
      visibility: :metadata,
      contact_policy: :none,
      exclude_group_emails: true,
      exclude_non_professional_emails: true
    })

    given("crm.disconnect_account", %{connected_account_id: old})
    before = Crm.Accounts.ConnectionHistory.read(old)

    assert {:ok, :queued} =
             complete(
               @owner,
               :google,
               pending(:google, %{@choices | "mail" => "share_everything"})
             )

    assert [
             %{
               connected_account_id: id,
               mail_visibility: :share_everything,
               calendar_visibility: :metadata
             }
           ] = rows()

    assert id != old
    assert Crm.Accounts.ConnectionHistory.read(old) == before
    refute Tokens.connected?(old)
  end

  defp open(provider, address \\ @address),
    do:
      given("crm.connect_account", %{provider: provider, handle: address}, :connected_account_id)

  defp rows,
    do: ContractCall.rows(@owner, "crm.connected_accounts_of_member", %{owner_id: @owner.subject})

  defp pending(provider, params) do
    {:ok, attempt} = AccountConnection.begin_oauth(@owner, provider, params)
    attempt
  end

  defp complete(actor, provider, attempt) do
    stub(@address)
    finish(actor, provider, attempt)
  end

  defp finish(actor, provider, attempt),
    do:
      AccountConnection.complete(
        actor,
        provider,
        "fixture",
        attempt,
        "https://crm.example.test/callback"
      )

  defp stub(address) do
    Req.Test.stub(Providers, fn conn ->
      body =
        case conn.request_path do
          "/oauth2/v3/userinfo" ->
            %{"email" => address}

          "/v1.0/me" ->
            %{"mail" => address}

          path ->
            assert String.ends_with?(path, "/token")
            %{"access_token" => "synthetic", "refresh_token" => "synthetic"}
        end

      Req.Test.json(conn, body)
    end)
  end
end
