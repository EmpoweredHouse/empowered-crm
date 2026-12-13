defmodule Crm.Import.OutlookCalendar do
  @moduledoc """
  An Outlook calendar, read through Microsoft Graph's calendar view delta: the first run takes
  the meetings from 30 days back to a year ahead, each later run what changed since, by the delta
  link it kept. A removed or cancelled meeting comes back cancelled.
  """

  alias Crm.Import.Http

  @api "https://graph.microsoft.com/v1.0/me/calendarView/delta"
  @pages 5

  @doc "The meetings since `cursor`, and the cursor to go on from."
  @spec fetch(Http.credentials(), String.t() | nil) ::
          {:ok, [map()], String.t()} | {:error, term()}
  def fetch(token, nil) do
    now = DateTime.utc_now()

    query =
      URI.encode_query(%{
        startDateTime: now |> DateTime.add(-30, :day) |> DateTime.to_iso8601(),
        endDateTime: now |> DateTime.add(365, :day) |> DateTime.to_iso8601()
      })

    pages(token, @api <> "?" <> query, @pages, [])
  end

  def fetch(token, link), do: pages(token, link, @pages, [])

  defp pages(_token, link, 0, acc), do: {:ok, acc, link}

  defp pages(token, link, left, acc) do
    with {:ok, body} <- Http.get(token, link, [], [{"prefer", ~s(outlook.timezone="UTC")}]) do
      found = Enum.map(body["value"] || [], &normalize/1)

      case body do
        %{"@odata.nextLink" => next} -> pages(token, next, left - 1, acc ++ found)
        %{"@odata.deltaLink" => delta} -> {:ok, acc ++ found, delta}
        _neither -> {:ok, acc ++ found, link}
      end
    end
  end

  @doc false
  def normalize(%{"@removed" => _} = event),
    do: %{
      provider_id: event["id"],
      cancelled: true,
      private: false,
      attendees: [],
      organizer: nil
    }

  def normalize(event) do
    organizer = get_in(event, ["organizer", "emailAddress"]) || %{}

    %{
      provider_id: event["id"],
      cancelled: event["isCancelled"] == true,
      private: event["sensitivity"] in ["private", "confidential"],
      title: event["subject"],
      description: event["bodyPreview"],
      location: get_in(event, ["location", "displayName"]),
      starts_at: at(event["start"]),
      ends_at: at(event["end"]),
      full_day: event["isAllDay"] == true,
      ical_uid: event["iCalUId"],
      conference_solution: event["onlineMeetingProvider"],
      conference_link: get_in(event, ["onlineMeeting", "joinUrl"]),
      organizer: handle(organizer),
      attendees:
        for a <- event["attendees"] || [], email = a["emailAddress"], email["address"] do
          %{
            handle: String.downcase(email["address"]),
            display_name: email["name"],
            organizer: false,
            response_status: response(get_in(a, ["status", "response"]))
          }
        end
    }
  end

  defp handle(%{"address" => address} = email) when is_binary(address),
    do: %{handle: String.downcase(address), display_name: email["name"]}

  defp handle(_none), do: nil

  defp response("accepted"), do: :accepted
  defp response("organizer"), do: :accepted
  defp response("declined"), do: :declined
  defp response("tentativelyAccepted"), do: :tentative
  defp response(_none), do: :needs_action

  # Graph gives UTC times without an offset when asked for UTC.
  defp at(%{"dateTime" => text} = value) when is_binary(text) do
    cond do
      Regex.match?(~r/(Z|[+-]\d{2}:?\d{2})$/, text) -> Crm.Import.Exchange.parse(text)
      value["timeZone"] in ["UTC", "Etc/UTC"] -> utc(text)
      true -> nil
    end
  end

  defp at(_none), do: nil

  defp utc(text) do
    case NaiveDateTime.from_iso8601(text) do
      {:ok, naive} -> DateTime.from_naive!(naive, "Etc/UTC")
      _error -> nil
    end
  end
end
