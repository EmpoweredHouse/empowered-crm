defmodule Crm.Import.Gmail do
  @moduledoc """
  A Gmail mailbox, read: the first run takes the last 30 days but drafts and chats, and keeps the
  mailbox's history id; each later run takes the messages added since. A run reads every page, up
  to 500 messages: the first run's 500 newest, and a later run goes on from where it stopped. Each message is read whole,
  for its headers and its plain text.
  """

  alias Crm.Import.{Addresses, Exchange, Http}

  @api "https://gmail.googleapis.com/gmail/v1/users/me"
  @page 50
  @pages 10

  @doc "The messages since `cursor`, and the cursor to go on from."
  @spec fetch(Http.credentials(), String.t() | nil) ::
          {:ok, [map()], String.t()} | {:error, term()}
  def fetch(token, nil) do
    with {:ok, %{"historyId" => history}} <- Http.get(token, @api <> "/profile"),
         {:ok, ids, _more?} <-
           pages(token, "/messages", [q: "newer_than:30d -in:drafts -in:chats"], fn body ->
             Enum.map(body["messages"] || [], & &1["id"])
           end),
         {:ok, messages} <- read(token, ids) do
      {:ok, messages, history}
    end
  end

  def fetch(token, history) do
    with {:ok, records, more?} <-
           pages(token, "/history", [startHistoryId: history, historyTypes: "messageAdded"], fn
             body -> [{body["historyId"], body["history"] || []}]
           end),
         ids =
           for(
             {_at, page} <- records,
             h <- page,
             added <- h["messagesAdded"] || [],
             do: added["message"]["id"]
           )
           |> Enum.uniq(),
         {:ok, messages} <- read(token, ids) do
      {:ok, messages, next(records, more?, history)}
    end
  end

  # Read whole, the history ends at the mailbox's history id; cut short, at the last record read,
  # which the next run goes on after.
  defp next(records, true, history) do
    case records |> Enum.flat_map(&elem(&1, 1)) |> List.last() do
      %{"id" => id} -> id
      _none -> history
    end
  end

  defp next(records, false, history) do
    case List.last(records) do
      {at, _page} when is_binary(at) -> at
      _none -> history
    end
  end

  # Every page of `path`, as `take` reads each, `@pages` at most: whether pages were left over.
  defp pages(token, path, params, take, page_token \\ nil, acc \\ [], count \\ 0)

  defp pages(_token, _path, _params, _take, page_token, acc, @pages),
    do: {:ok, acc, page_token != nil}

  defp pages(token, path, params, take, page_token, acc, count) do
    params = Keyword.merge(params, maxResults: @page)
    params = if page_token, do: Keyword.put(params, :pageToken, page_token), else: params

    case Http.get(token, @api <> path, params) do
      {:ok, body} ->
        acc = acc ++ take.(body)

        case body["nextPageToken"] do
          nil -> {:ok, acc, false}
          next -> pages(token, path, params, take, next, acc, count + 1)
        end

      error ->
        error
    end
  end

  defp read(token, ids) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case read_one(token, id) do
        {:ok, %{"id" => ^id} = message} -> {:cont, {:ok, [normalize(message) | acc]}}
        {:ok, _} -> {:cont, {:ok, [%{provider_id: nil, draft: false} | acc]}}
        {:error, :expired_cursor} -> {:cont, {:ok, acc}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, messages} -> {:ok, messages |> Enum.reverse() |> Enum.reject(& &1.draft)}
      error -> error
    end
  end

  defp read_one(token, id) do
    if Crm.Import.Retry.readable?(%{provider_id: id}),
      do:
        Http.get(token, @api <> "/messages/" <> URI.encode(id, &URI.char_unreserved?/1),
          format: "full"
        ),
      else: {:ok, %{}}
  end

  @doc false
  def normalize(message) do
    headers =
      Map.new(
        get_in(message, ["payload", "headers"]) || [],
        &{String.downcase(&1["name"]), &1["value"]}
      )

    at = Exchange.gmail(message)

    unreliable =
      message["internalDateSource"] == "dateHeader" or message["migrated"] == true or
        "SENT" in (message["labelIds"] || [])

    %{
      gmail_acceptance: unless(unreliable, do: at),
      provider_id: message["id"],
      thread_id: message["threadId"],
      header_message_id: headers["message-id"] || message["id"],
      from: headers["from"] |> Addresses.parse() |> List.first(),
      to: Addresses.parse(headers["to"]),
      cc: Addresses.parse(headers["cc"]),
      bcc: Addresses.parse(headers["bcc"]),
      subject: headers["subject"],
      text: text(message["payload"]) || message["snippet"],
      received_at: at || DateTime.utc_now(),
      draft: "DRAFT" in (message["labelIds"] || []),
      list: Map.has_key?(headers, "list-id") or headers["precedence"] in ["bulk", "list"]
    }
  end

  defp text(%{"mimeType" => "text/plain", "body" => %{"data" => data}}) when is_binary(data),
    do: decode(data)

  defp text(%{"parts" => parts}) when is_list(parts), do: Enum.find_value(parts, &text/1)
  defp text(_payload), do: nil

  defp decode(data) do
    case Base.url_decode64(data, padding: false) do
      {:ok, text} -> text
      :error -> nil
    end
  end
end
