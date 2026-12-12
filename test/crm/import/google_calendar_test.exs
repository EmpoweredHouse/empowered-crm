defmodule Crm.Import.GoogleCalendarTest do
  use ExUnit.Case, async: false

  alias Crm.Import.GoogleCalendar

  # Six pages of one meeting each, the last with the sync token.
  defp calendar do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      page = String.to_integer(conn.query_params["pageToken"] || "1")
      item = %{"id" => "e#{page}", "status" => "confirmed", "summary" => "Meeting #{page}"}

      if page < 6,
        do: Req.Test.json(conn, %{"items" => [item], "nextPageToken" => "#{page + 1}"}),
        else: Req.Test.json(conn, %{"items" => [item], "nextSyncToken" => "sync-1"})
    end)
  end

  test "a calendar longer than a run's pages is read on by the next run, to its sync token" do
    calendar()

    assert {:ok, first, cursor} = GoogleCalendar.fetch(fn -> {:ok, "token"} end, nil)
    assert length(first) == 5
    assert is_binary(cursor)

    assert {:ok, [%{provider_id: "e6"}], "sync-1"} =
             GoogleCalendar.fetch(fn -> {:ok, "token"} end, cursor)
  end

  test "a page Google no longer takes starts the calendar over" do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case conn.query_params["pageToken"] do
        "stale" -> Plug.Conn.send_resp(conn, 400, "")
        nil -> Req.Test.json(conn, %{"items" => [], "nextSyncToken" => "sync-2"})
      end
    end)

    cursor = "page:" <> Jason.encode!(%{"syncToken" => "sync-1", "pageToken" => "stale"})
    assert {:ok, [], "sync-2"} = GoogleCalendar.fetch(fn -> {:ok, "token"} end, cursor)
  end
end
