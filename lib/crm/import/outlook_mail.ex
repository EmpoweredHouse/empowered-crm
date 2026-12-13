defmodule Crm.Import.OutlookMail do
  @moduledoc """
  An Outlook mailbox, read through Microsoft Graph's delta of the inbox and the sent items: the
  first run takes what each holds, each later run what changed since, by the delta links it kept.
  Drafts and removed messages are left out.
  """

  alias Crm.Import.{Exchange, Http}

  @graph "https://graph.microsoft.com/v1.0/me/mailFolders/"
  @folders ~w(inbox sentitems)
  @select "subject,from,toRecipients,ccRecipients,bccRecipients,receivedDateTime,sentDateTime,internetMessageId,conversationId,body,isDraft"
  @pages 5

  @spec selection() :: String.t()
  def selection, do: @select

  @doc "The messages since `cursor`, and the cursor to go on from."
  @spec fetch(Http.credentials(), String.t() | nil) ::
          {:ok, [map()], String.t()} | {:error, term()}
  def fetch(token, cursor) do
    links = if cursor, do: Jason.decode!(cursor), else: %{}

    Enum.reduce_while(@folders, {:ok, [], %{}}, fn folder, {:ok, messages, kept} ->
      start = links[folder] || @graph <> folder <> "/messages/delta?$select=" <> @select

      case pages(token, start, @pages, []) do
        {:ok, found, link} -> {:cont, {:ok, messages ++ found, Map.put(kept, folder, link)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, messages, kept} -> {:ok, messages, Jason.encode!(kept)}
      error -> error
    end
  end

  defp pages(_token, link, 0, acc), do: {:ok, acc, link}

  defp pages(token, link, left, acc) do
    with {:ok, body} <-
           Http.get(token, link, [], [{"prefer", ~s(outlook.body-content-type="text")}]) do
      found =
        for m <- body["value"] || [],
            not Map.has_key?(m, "@removed"),
            m["isDraft"] != true,
            do: normalize(m)

      case body do
        %{"@odata.nextLink" => next} -> pages(token, next, left - 1, acc ++ found)
        %{"@odata.deltaLink" => delta} -> {:ok, acc ++ found, delta}
        _neither -> {:ok, acc ++ found, link}
      end
    end
  end

  @doc false
  def normalize(m) do
    received = Exchange.parse(m["receivedDateTime"])

    %{
      provider_id: m["id"],
      thread_id: m["conversationId"] || m["id"],
      header_message_id: m["internetMessageId"] || m["id"],
      from: address(get_in(m, ["from", "emailAddress"])),
      to: addresses(m["toRecipients"]),
      cc: addresses(m["ccRecipients"]),
      bcc: addresses(m["bccRecipients"]),
      subject: m["subject"],
      text: get_in(m, ["body", "content"]),
      received_at: received || DateTime.utc_now(),
      outlook: {received, Exchange.parse(m["sentDateTime"])},
      draft: m["isDraft"] == true,
      list: false
    }
  end

  defp addresses(list),
    do: list |> List.wrap() |> Enum.map(&address(&1["emailAddress"])) |> Enum.reject(&is_nil/1)

  defp address(%{"address" => address} = email) when is_binary(address),
    do: %{handle: String.downcase(address), display_name: email["name"]}

  defp address(_none), do: nil
end
