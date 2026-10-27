defmodule Crm.Import.GoogleCalendar do
  @moduledoc """
  A Google calendar, read: the first run takes the primary calendar's meetings from 30 days back,
  each recurring one as its occurrences, and keeps the sync token; each later run takes what
  changed since, cancellations included.
  """

  alias Crm.Import.Http

  @api "https://www.googleapis.com/calendar/v3/calendars/primary/events"
  @pages 5

  @doc "The meetings since `cursor`, and the cursor to go on from."
  @spec fetch(String.t(), String.t() | nil) :: {:ok, [map()], String.t()} | {:error, term()}
  def fetch(token, nil) do
    since = DateTime.utc_now() |> DateTime.add(-30, :day) |> DateTime.to_iso8601()
    pages(token, [singleEvents: true, timeMin: since, maxResults: 250], @pages, [], nil)
  end

  def fetch(token, sync_token),
    do: pages(token, [syncToken: sync_token, maxResults: 250], @pages, [], sync_token)

  defp pages(token, params, left, acc, fallback) do
    with {:ok, body} <- Http.get(token, @api, params) do
      found = Enum.map(body["items"] || [], &normalize/1)

      cond do
        body["nextSyncToken"] ->
          {:ok, acc ++ found, body["nextSyncToken"]}

        body["nextPageToken"] && left > 1 ->
          pages(
            token,
            Keyword.put(params, :pageToken, body["nextPageToken"]),
            left - 1,
            acc ++ found,
            fallback
          )

        true ->
          {:ok, acc ++ found, fallback}
      end
    end
  end

  @doc false
  def normalize(event) do
    organizer = event["organizer"] || %{}

    %{
      provider_id: event["id"],
      cancelled: event["status"] == "cancelled",
      private: event["visibility"] in ["private", "confidential"],
      title: event["summary"],
      description: event["description"],
      location: event["location"],
      starts_at: at(event["start"]),
      ends_at: at(event["end"]),
      full_day: is_map(event["start"]) and Map.has_key?(event["start"], "date"),
      ical_uid: event["iCalUID"],
      conference_solution: get_in(event, ["conferenceData", "conferenceSolution", "name"]),
      conference_link: event["hangoutLink"],
      organizer: handle(organizer["email"], organizer["displayName"]),
      attendees:
        for a <- event["attendees"] || [], a["email"] do
          %{
            handle: String.downcase(a["email"]),
            display_name: a["displayName"],
            organizer: a["organizer"] == true,
            response_status: response(a["responseStatus"])
          }
        end
    }
  end

  defp handle(nil, _name), do: nil
  defp handle(email, name), do: %{handle: String.downcase(email), display_name: name}

  defp response("accepted"), do: :accepted
  defp response("declined"), do: :declined
  defp response("tentative"), do: :tentative
  defp response(_needs_action), do: :needs_action

  defp at(%{"dateTime" => text}), do: parse(text)

  defp at(%{"date" => date}),
    do:
      with(
        {:ok, d} <- Date.from_iso8601(date),
        do: DateTime.new!(d, ~T[00:00:00]),
        else: (_ -> nil)
      )

  defp at(_none), do: nil

  defp parse(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _offset} -> at
      _error -> nil
    end
  end
end
