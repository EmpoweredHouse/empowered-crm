defmodule Crm.Import.Gmail do
  @moduledoc """
  A Gmail mailbox, read: the first run takes the last 30 days but drafts and chats, and keeps the
  mailbox's history id; each later run takes the messages added since. Each message is read whole,
  for its headers and its plain text.
  """

  alias Crm.Import.{Addresses, Http}

  @api "https://gmail.googleapis.com/gmail/v1/users/me"
  @page 50

  @doc "The messages since `cursor`, and the cursor to go on from."
  @spec fetch(String.t(), String.t() | nil) :: {:ok, [map()], String.t()} | {:error, term()}
  def fetch(token, nil) do
    with {:ok, %{"historyId" => history}} <- Http.get(token, @api <> "/profile"),
         {:ok, body} <-
           Http.get(token, @api <> "/messages",
             maxResults: @page,
             q: "newer_than:30d -in:drafts -in:chats"
           ),
         {:ok, messages} <- read(token, Enum.map(body["messages"] || [], & &1["id"])) do
      {:ok, messages, history}
    end
  end

  def fetch(token, history) do
    with {:ok, body} <-
           Http.get(token, @api <> "/history",
             startHistoryId: history,
             historyTypes: "messageAdded",
             maxResults: @page
           ),
         ids =
           for(
             h <- body["history"] || [],
             added <- h["messagesAdded"] || [],
             do: added["message"]["id"]
           )
           |> Enum.uniq(),
         {:ok, messages} <- read(token, ids) do
      {:ok, messages, body["historyId"] || history}
    end
  end

  defp read(token, ids) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case Http.get(token, @api <> "/messages/" <> id, format: "full") do
        {:ok, message} -> {:cont, {:ok, [normalize(message) | acc]}}
        {:error, :expired_cursor} -> {:cont, {:ok, acc}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, messages} -> {:ok, messages |> Enum.reverse() |> Enum.reject(& &1.draft)}
      error -> error
    end
  end

  @doc false
  def normalize(message) do
    headers =
      Map.new(
        get_in(message, ["payload", "headers"]) || [],
        &{String.downcase(&1["name"]), &1["value"]}
      )

    %{
      provider_id: message["id"],
      thread_id: message["threadId"],
      header_message_id: headers["message-id"] || message["id"],
      from: headers["from"] |> Addresses.parse() |> List.first(),
      to: Addresses.parse(headers["to"]),
      cc: Addresses.parse(headers["cc"]),
      bcc: Addresses.parse(headers["bcc"]),
      subject: headers["subject"],
      text: text(message["payload"]) || message["snippet"],
      received_at: received_at(message["internalDate"]),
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

  defp received_at(ms) when is_binary(ms),
    do: DateTime.from_unix!(String.to_integer(ms), :millisecond)

  defp received_at(_none), do: DateTime.utc_now()
end
