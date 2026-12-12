defmodule Crm.Import.ContactsTest do
  use Crm.DataCase, async: false
  use Oban.Testing, repo: Crm.Repo

  alias Crm.Accounts.Tokens
  alias Crm.Import.{Contacts, Job}
  alias CrmWeb.ContractCall
  alias EhosContract.Actor

  @tim Actor.credential("member-tim", CrmWeb.LiveCase.member_capabilities())

  defp account(policy \\ :sent) do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.connect_account", %{
        provider: :google,
        handle: "tim@apple.dev"
      })

    id = receipt.identity.connected_account_id

    {:ok, _} =
      ContractCall.command(@tim, "crm.configure_mail", %{
        connected_account_id: id,
        visibility: :share_everything,
        contact_policy: policy,
        exclude_non_professional_emails: true,
        exclude_group_emails: true
      })

    :ok =
      Tokens.put(id, :google, %{
        refresh_token: "r",
        access_token: "a",
        expires_at: DateTime.add(DateTime.utc_now(), 3600)
      })

    id
  end

  defp gmail(messages) do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/gmail/v1/users/me/profile" ->
          Req.Test.json(conn, %{"historyId" => "100"})

        "/gmail/v1/users/me/messages" ->
          Req.Test.json(conn, %{"messages" => Enum.map(Map.keys(messages), &%{"id" => &1})})

        "/gmail/v1/users/me/messages/" <> id ->
          Req.Test.json(conn, message(id, Map.fetch!(messages, id)))

        # A later run is given the same messages again, as a history that repeats itself.
        "/gmail/v1/users/me/history" ->
          added = for id <- Map.keys(messages), do: %{"message" => %{"id" => id}}
          Req.Test.json(conn, %{"historyId" => "101", "history" => [%{"messagesAdded" => added}]})
      end
    end)
  end

  defp message(id, {from, to}) do
    %{
      "id" => id,
      "threadId" => "t-" <> id,
      "internalDate" => "1790000000000",
      "labelIds" => ["INBOX"],
      "payload" => %{
        "mimeType" => "text/plain",
        "headers" => [
          %{"name" => "From", "value" => from},
          %{"name" => "To", "value" => to},
          %{"name" => "Subject", "value" => "Hi"}
        ],
        "body" => %{"data" => Base.url_encode64("Hi", padding: false)}
      }
    }
  end

  defp people, do: ContractCall.rows(@tim, "crm.list_people")
  defp companies, do: ContractCall.rows(@tim, "crm.list_companies")
  defp run(id), do: assert(:ok = perform_job(Job, %{connected_account_id: id, kind: "mail"}))

  test "the recipients of what the owner sent are added once, each at their domain's company" do
    id = account()

    gmail(%{
      "m1" =>
        {"tim@apple.dev",
         ~s("Brian Chesky" <brian@airbnb.com>, nathan.blecharczyk@airbnb.com, anna@gmail.com)},
      "m2" => {"patrick@stripe.com", "tim@apple.dev"}
    })

    run(id)

    assert [%{name: "Airbnb", company_id: airbnb}] = companies()

    assert [
             %{name: %{first_name: "Brian", last_name: "Chesky"}, company_id: ^airbnb},
             %{name: %{first_name: "Nathan", last_name: "Blecharczyk"}, company_id: ^airbnb}
           ] = Enum.sort_by(people(), & &1.name.first_name)

    # The email names the people it created.
    [brian | _] = Enum.sort_by(people(), & &1.name.first_name)

    assert {:ok, [_email]} =
             ContractCall.query(@tim, "crm.emails_of_record", %{record_id: brian.person_id})

    run(id)
    assert length(people()) == 2
  end

  test "everyone in what the owner sent and received, when the account says so" do
    id = account(:sent_and_received)
    gmail(%{"m1" => {"patrick@stripe.com", "tim@apple.dev"}})
    run(id)

    assert [%{emails: %{primary_email: "patrick@stripe.com"}}] = people()
  end

  test "nobody, when the account says never" do
    id = account(:none)
    gmail(%{"m1" => {"tim@apple.dev", "brian@airbnb.com"}})
    run(id)
    assert [] = people()
  end

  test "a person in the trash is restored rather than added again" do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.add_person", %{emails: %{primary_email: "brian@airbnb.com"}})

    brian = receipt.identity.person_id
    {:ok, _} = ContractCall.command(@tim, "crm.delete_person", %{person_id: brian})

    id = account()
    gmail(%{"m1" => {"tim@apple.dev", "brian@airbnb.com"}})
    run(id)

    assert [%{person_id: ^brian, company_id: company}] = people()
    assert [%{company_id: ^company}] = companies()
  end

  test "a company trashed since an import added it is added again, not linked to" do
    id = account()
    gmail(%{"m1" => {"tim@apple.dev", "brian@airbnb.com"}})
    run(id)
    [%{company_id: first}] = companies()
    {:ok, _} = ContractCall.command(@tim, "crm.delete_company", %{company_id: first})

    gmail(%{"m2" => {"tim@apple.dev", "nathan@airbnb.com"}})
    run(id)

    assert [%{company_id: second}] = companies()
    assert second != first

    assert %{company_id: ^second} =
             Enum.find(people(), &(&1.emails.primary_email == "nathan@airbnb.com"))
  end

  test "a person an import restored, deleted again, is restored again when met again" do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.add_person", %{emails: %{primary_email: "brian@airbnb.com"}})

    brian = receipt.identity.person_id
    id = account()

    for message <- ["m1", "m2"] do
      {:ok, _} = ContractCall.command(@tim, "crm.delete_person", %{person_id: brian})
      gmail(%{message => {"tim@apple.dev", "brian@airbnb.com"}})
      run(id)
      assert [%{person_id: ^brian}] = people()
    end
  end

  test "a person matched is left as they are, and their company not added" do
    {:ok, _} =
      ContractCall.command(@tim, "crm.add_person", %{emails: %{primary_email: "brian@airbnb.com"}})

    id = account()
    gmail(%{"m1" => {"tim@apple.dev", "brian@airbnb.com"}})
    run(id)

    assert [%{company_id: nil}] = people()
    assert [] = companies()
  end

  test "a meeting's attendees are added as the calendar policy says" do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.connect_account", %{
        provider: :google,
        handle: "tim@apple.dev"
      })

    id = receipt.identity.connected_account_id

    :ok =
      Tokens.put(id, :google, %{
        refresh_token: "r",
        access_token: "a",
        expires_at: DateTime.add(DateTime.utc_now(), 3600)
      })

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      Req.Test.json(conn, %{
        "nextSyncToken" => "s1",
        "items" => [
          %{
            "id" => "e1",
            "status" => "confirmed",
            "summary" => "Kick-off",
            "start" => %{"dateTime" => "2026-11-05T15:00:00Z"},
            "end" => %{"dateTime" => "2026-11-05T16:00:00Z"},
            "organizer" => %{"email" => "patrick@stripe.com", "displayName" => "Patrick Collison"},
            "attendees" => [%{"email" => "tim@apple.dev", "responseStatus" => "accepted"}]
          }
        ]
      })
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert [%{name: %{first_name: "Patrick", last_name: "Collison"}}] = people()
    assert [%{name: "Stripe"}] = companies()
  end

  test "a name comes from the display name, or else from the address" do
    assert %{first_name: "Brian", last_name: "Chesky"} =
             Contacts.name(%{handle: "x@y.com", display_name: "Brian Chesky"})

    assert %{first_name: "John", last_name: "Doe"} =
             Contacts.name(%{handle: "john.doe@acme.com", display_name: nil})

    assert "Airbnb" = Contacts.company_name("airbnb.com")
  end

  test "disconnect before the last detail returns prevents both contacts and the message" do
    id = account()

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/gmail/v1/users/me/profile" ->
          Req.Test.json(conn, %{"historyId" => "100"})

        "/gmail/v1/users/me/messages" ->
          Req.Test.json(conn, %{"messages" => [%{"id" => "late"}]})

        "/gmail/v1/users/me/messages/late" ->
          assert {:ok, _} =
                   ContractCall.command(@tim, "crm.disconnect_account", %{
                     connected_account_id: id
                   })

          Req.Test.json(conn, message("late", {"tim@apple.dev", "late@airbnb.com"}))
      end
    end)

    run(id)
    assert people() == []
    assert companies() == []
    assert Crm.Repo.aggregate("emails", :count) == 0
    assert Crm.Import.Sync.status(id) == %{}
  end
end
