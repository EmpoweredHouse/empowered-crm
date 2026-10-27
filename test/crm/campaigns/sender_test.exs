defmodule Crm.Campaigns.SenderTest do
  use CrmWeb.ConnCase, async: false
  use Oban.Testing, repo: Crm.Repo

  alias Crm.Campaigns.{Sender, TestMailer}
  alias CrmWeb.ContractCall
  alias EhOsContract.Actor

  @tim Actor.credential("member-tim", CrmWeb.LiveCase.member_capabilities())

  defp cmd(name, input) do
    {:ok, receipt} = ContractCall.command(@tim, name, input)
    receipt.identity
  end

  defp person(email) do
    emails = if email, do: %{primary_email: email}
    cmd("crm.add_person", %{name: %{first_name: "P"}, emails: emails}).person_id
  end

  defp campaign(people, text \\ "Hello, see [our news](https://example.org/news).") do
    %{list_id: list} = cmd("crm.create_list", %{name: "Customers"})
    for p <- people, do: cmd("crm.add_to_list", %{list_id: list, person_id: p})

    %{campaign_id: id} =
      cmd("crm.create_campaign", %{
        name: "Launch",
        subject: "We launched",
        list_id: list,
        body: %{markdown: text}
      })

    cmd("crm.schedule_campaign", %{
      campaign_id: id,
      send_at: DateTime.add(DateTime.utc_now(), -60)
    })

    id
  end

  defp find(id), do: ContractCall.row(@tim, "crm.find_campaign", %{campaign_id: id})

  defp deliveries(id),
    do: ContractCall.rows(@tim, "crm.deliveries_of_campaign", %{campaign_id: id})

  test "a due campaign is sent, one message a recipient, and finishes" do
    brian = person("brian@airbnb.com")
    patrick = person("patrick@stripe.com")
    id = campaign([brian, patrick])

    assert :ok = perform_job(Sender, %{})

    assert_received {:delivered,
                     [
                       to: [{:address, "brian@airbnb.com"}],
                       subject: "We launched",
                       text: text,
                       html: html
                     ]}

    assert text =~ "/c/l/"
    assert html =~ "/c/o/"
    assert html =~ "Unsubscribe"
    refute html =~ "https://example.org/news\""
    assert_received {:delivered, [{:to, [{:address, "patrick@stripe.com"}]} | _]}

    assert %{status: :sent, queued: 2, sent: 2} = find(id)
  end

  test "who unsubscribed, is gone or has no email is skipped" do
    gone = person("gone@x.org")
    cmd("crm.delete_person", %{person_id: gone})
    none = person(nil)
    out = person("out@x.org")

    {:ok, _} =
      EhOsContract.record(
        Crm.Contracts.Campaigns,
        %Crm.Contracts.Campaigns.Events.Unsubscribed{person_id: out},
        actor: Actor.system(:recipient)
      )

    id = campaign([gone, none, out])

    assert :ok = perform_job(Sender, %{})
    refute_received {:delivered, _}

    assert %{status: :sent, skipped: 3} = find(id)

    assert Enum.sort(Enum.map(deliveries(id), & &1.reason)) ==
             Enum.sort([:person_gone, :no_email, :unsubscribed])
  end

  test "60 calls a minute at most, and the rest the next minute" do
    people = for i <- 1..61, do: person("p#{i}@x.org")
    id = campaign(people)

    assert :ok = perform_job(Sender, %{})
    assert %{status: :sending, sent: 60} = find(id)

    assert :ok = perform_job(Sender, %{})
    assert %{status: :sent, sent: 61} = find(id)
  end

  test "without an agreement nothing is sent, and the campaign waits" do
    id = campaign([person("brian@airbnb.com")])
    TestMailer.answer(fn _ -> {:error, :not_agreed} end)

    assert :ok = perform_job(Sender, %{})
    assert %{status: :sending, sent: 0, failed: 0} = find(id)

    TestMailer.answer(fn _ -> {:ok, [%{sent?: true, message_id: "<1@relay>"}]} end)
    assert :ok = perform_job(Sender, %{})
    assert %{status: :sent, sent: 1} = find(id)
  end

  test "an outcome unknown fails the delivery rather than sending it twice" do
    id = campaign([person("brian@airbnb.com")])
    TestMailer.answer(fn _ -> {:error, :outcome_unknown} end)

    assert :ok = perform_job(Sender, %{})
    assert %{status: :sent_with_errors, failed: 1} = find(id)
    assert [%{state: :failed, failure: "outcome_unknown"}] = deliveries(id)
  end

  test "a message cut off on its way is failed, never sent again" do
    id = campaign([person("brian@airbnb.com")])
    TestMailer.answer(fn _ -> raise "the node went down" end)
    assert_raise RuntimeError, fn -> perform_job(Sender, %{}) end
    assert_received {:delivered, _message}

    # Found by a run later on.
    Crm.Repo.update_all("campaign_sends_in_flight",
      set: [started_at: DateTime.add(DateTime.utc_now(), -11 * 60)]
    )

    TestMailer.answer(fn _ -> {:ok, [%{sent?: true, message_id: "<1@relay>"}]} end)
    assert :ok = perform_job(Sender, %{})
    refute_received {:delivered, _message}
    assert [%{state: :failed, failure: "outcome_unknown"}] = deliveries(id)
  end

  test "a message another run is sending this minute is left to it" do
    id = campaign([person("brian@airbnb.com")])
    TestMailer.answer(fn _ -> {:error, :not_agreed} end)
    assert :ok = perform_job(Sender, %{})
    assert_received {:delivered, _refused}
    [%{delivery_id: delivery}] = deliveries(id)

    # Another node's run has begun its call.
    Crm.Repo.insert_all("campaign_sends_in_flight", [
      %{delivery_id: delivery, started_at: DateTime.utc_now()}
    ])

    assert :ok = perform_job(Sender, %{})
    refute_received {:delivered, _message}
    assert [%{state: :sending}] = deliveries(id)
  end

  test "a cancelled campaign's delivery left waiting is not left sending" do
    id = campaign([person("brian@airbnb.com")])
    TestMailer.answer(fn _ -> {:error, :not_agreed} end)
    assert :ok = perform_job(Sender, %{})
    assert [%{state: :sending}] = deliveries(id)

    cmd("crm.cancel_campaign", %{campaign_id: id})
    assert :ok = perform_job(Sender, %{})
    assert [%{state: :failed, failure: "cancelled"}] = deliveries(id)
  end

  test "a cancelled campaign's queued deliveries are skipped" do
    people = for i <- 1..61, do: person("p#{i}@x.org")
    id = campaign(people)
    assert :ok = perform_job(Sender, %{})
    cmd("crm.cancel_campaign", %{campaign_id: id})

    assert :ok = perform_job(Sender, %{})
    assert %{status: :cancelled, sent: 60, skipped: 1} = find(id)
  end

  test "a person brought back who unsubscribes again from the same message is unsubscribed" do
    brian = person("brian@airbnb.com")
    campaign([brian])
    assert :ok = perform_job(Sender, %{})
    assert_received {:delivered, message}
    [unsubscribe] = Regex.run(~r{/c/u/[^"]+}, message[:html])

    build_conn() |> post(unsubscribe)
    cmd("crm.resubscribe_person", %{person_id: brian})
    assert [] = ContractCall.rows(@tim, "crm.suppressed_people")

    assert build_conn() |> post(unsubscribe) |> html_response(200) =~ "You are unsubscribed"
    assert [%{person_id: ^brian}] = ContractCall.rows(@tim, "crm.suppressed_people")
  end

  test "a message's links record an open and a click once, and unsubscribe after asking", %{
    conn: conn
  } do
    brian = person("brian@airbnb.com")
    id = campaign([brian])
    assert :ok = perform_job(Sender, %{})
    assert_received {:delivered, message}

    [open] = Regex.run(~r{/c/o/[^"]+}, message[:html])
    [click] = Regex.run(~r{/c/l/[^"]+}, message[:html])
    [unsubscribe] = Regex.run(~r{/c/u/[^"]+}, message[:html])

    assert conn |> get(open) |> response(200)
    assert build_conn() |> get(open) |> response(200)
    assert redirected_to(build_conn() |> get(click), 302) == "https://example.org/news"
    build_conn() |> get(click)

    assert build_conn() |> get(unsubscribe) |> html_response(200) =~ "Stop receiving"
    assert %{opened: 1, clicked: 1, unsubscribed: 0} = find(id)

    assert build_conn() |> post(unsubscribe) |> html_response(200) =~ "You are unsubscribed"
    build_conn() |> post(unsubscribe)
    assert %{unsubscribed: 1} = find(id)
    assert [%{person_id: ^brian}] = ContractCall.rows(@tim, "crm.suppressed_people")

    assert build_conn() |> get("/c/l/forged") |> response(404)
  end
end
