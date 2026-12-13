defmodule Crm.Import.ExchangeTest do
  use ExUnit.Case, async: true

  alias Crm.Import.{Exchange, Gmail, OutlookMail, GoogleCalendar, OutlookCalendar, Evidence}
  alias Crm.Contracts.ImportEvidence.Events.MailRevisionObserved

  @now ~U[2026-12-10 14:00:00Z]

  test "only normal inbound Gmail acceptance is known, independent of display fallback" do
    message = %{
      "internalDate" => "1790000000000",
      "labelIds" => ["INBOX"],
      "payload" => %{
        "headers" => [%{"name" => "Date", "value" => "Mon, 1 Jan 2024 12:00:00 +0000"}]
      }
    }

    assert {:gmail_internal_date, at} =
             Exchange.verified(Gmail.normalize(message), :incoming, @now)

    assert DateTime.to_unix(at) == 1_790_000_000
    assert {:unknown, nil} == Exchange.verified(Gmail.normalize(message), :outgoing, @now)

    for attrs <- [
          %{},
          %{"internalDate" => "bad"},
          %{"internalDate" => "9999999999999999999999"},
          %{"internalDate" => "1900000000000"},
          Map.put(message, "labelIds", ["SENT"])
        ] do
      item = Gmail.normalize(attrs)
      assert %DateTime{} = item.received_at
      assert {:unknown, nil} == Exchange.verified(item, :incoming, @now)
    end
  end

  test "Outlook uses the directional instant and refuses contradictions and fallback" do
    raw = %{
      "receivedDateTime" => "2026-12-10T12:00:00Z",
      "sentDateTime" => "2026-12-10T11:00:00Z"
    }

    item = OutlookMail.normalize(raw)

    assert {:outlook_received_date_time, ~U[2026-12-10 12:00:00Z]} =
             Exchange.verified(item, :incoming, @now)

    assert {:outlook_sent_date_time, ~U[2026-12-10 11:00:00Z]} =
             Exchange.verified(item, :outgoing, @now)

    for direction <- [:incoming, :outgoing],
        attrs <- [
          %{},
          %{"receivedDateTime" => "invalid", "sentDateTime" => "bad"},
          Map.put(raw, "sentDateTime", "2026-12-10T13:00:00Z")
        ] do
      assert {:unknown, nil} == Exchange.verified(OutlookMail.normalize(attrs), direction, @now)
    end

    assert {:unknown, nil} ==
             Exchange.verified(
               OutlookMail.normalize(Map.delete(raw, "sentDateTime")),
               :outgoing,
               @now
             )
  end

  test "an offsetless local meeting is ambiguous outside an explicit UTC response" do
    time = %{"dateTime" => "2026-10-25T02:30:00", "timeZone" => "Europe/Warsaw"}

    for provider <- [GoogleCalendar, OutlookCalendar] do
      assert %{starts_at: nil} = provider.normalize(%{"start" => time})
    end
  end

  test "canonical manifest follows observation position and deduplicates redelivery" do
    obs = fn pos, id, revision ->
      struct!(MailRevisionObserved,
        attempt_id: "mail-5",
        connected_account_id: "account-1",
        owner_id: "owner-1",
        message_id: id,
        revision_position: revision,
        sender_id: "sender",
        direction: :incoming,
        provenance: :unknown,
        __meta__: %EhosContract.Meta{position: pos}
      )
    end

    a = obs.(21, "message-2", 16)
    b = obs.(22, "message-1", 14)

    assert {2, "e8913a807d3f6a8ac5e1c23f91a4452451d0db7374c0ee6cb7de0ceb2b79adf5"} ==
             Evidence.manifest([b, a, b])
  end
end
