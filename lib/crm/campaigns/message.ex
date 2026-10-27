defmodule Crm.Campaigns.Message do
  @moduledoc """
  A campaign's message for one delivery: its subject, its text and its HTML from the campaign's
  markdown, every link turned into the delivery's own redirect, an image that says it was
  opened, and the link to unsubscribe, which `links` gives (`CrmWeb.CampaignLinks`). The HTML is
  built from escaped text, so nothing a member wrote becomes markup.
  """

  @link ~r/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>()]+)/

  @doc "What `EhOsContract.Auth.Mail.deliver/1` sends, but the recipient."
  @spec build(map(), String.t(), module()) :: keyword()
  def build(campaign, delivery_id, links) do
    markdown = (campaign.body && Map.get(campaign.body, :markdown)) || ""
    unsubscribe = links.unsubscribe_url(delivery_id)

    [
      subject: campaign.subject,
      text: text(markdown, delivery_id, links) <> "\n\n--\nUnsubscribe: " <> unsubscribe,
      html: html(markdown, delivery_id, links, unsubscribe)
    ]
  end

  defp text(markdown, delivery_id, links) do
    Regex.replace(@link, markdown, fn
      _all, label, url, "" -> "#{label} (#{links.click_url(delivery_id, url)})"
      _all, "", "", url -> links.click_url(delivery_id, url)
    end)
  end

  defp html(markdown, delivery_id, links, unsubscribe) do
    paragraphs =
      markdown
      |> String.split(~r/\n\s*\n/, trim: true)
      |> Enum.map_join("\n", fn paragraph ->
        "<p>" <>
          (paragraph |> linked(delivery_id, links) |> String.replace("\n", "<br>")) <> "</p>"
      end)

    """
    <!doctype html><html><body style="font-family: sans-serif; line-height: 1.5;">
    #{paragraphs}
    <p style="font-size: 12px; color: #666;"><a href="#{escape(unsubscribe)}">Unsubscribe</a></p>
    <img src="#{escape(links.open_url(delivery_id))}" width="1" height="1" alt="">
    </body></html>
    """
  end

  # Text escaped, then each link of it made an anchor to the delivery's redirect.
  defp linked(paragraph, delivery_id, links) do
    parts = Regex.split(@link, paragraph, include_captures: true)

    Enum.map_join(parts, fn part ->
      case Regex.run(@link, part) do
        [^part, label, url] -> anchor(label, url, delivery_id, links)
        [^part, "", "", url] -> anchor(url, url, delivery_id, links)
        _text -> escape(part)
      end
    end)
  end

  defp anchor(label, url, delivery_id, links),
    do: ~s(<a href="#{escape(links.click_url(delivery_id, url))}">#{escape(label)}</a>)

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
