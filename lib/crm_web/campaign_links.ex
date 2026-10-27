defmodule CrmWeb.CampaignLinks do
  @moduledoc """
  The links in a campaign's message, each signed for its delivery with the endpoint's secret so
  that nobody can forge another's: the image that says it was opened, a link's redirect, which
  goes only where the message said, and the page that unsubscribes. They live as long as the
  campaign may be read, a year.
  """

  use CrmWeb, :verified_routes

  @salt "campaign link"
  @max_age 366 * 24 * 3600

  @doc "The image a message shows, which says it was opened."
  def open_url(delivery_id), do: url(~p"/c/o/#{sign({:open, delivery_id})}")

  @doc "A link of the message, through the delivery's redirect."
  def click_url(delivery_id, target), do: url(~p"/c/l/#{sign({:click, delivery_id, target})}")

  @doc "The page that unsubscribes the delivery's person."
  def unsubscribe_url(delivery_id), do: url(~p"/c/u/#{sign({:unsubscribe, delivery_id})}")

  @doc "What a token signs, or `:error` for one forged or too old."
  def verify(token) do
    case Phoenix.Token.verify(CrmWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, signed} -> {:ok, signed}
      {:error, _reason} -> :error
    end
  end

  defp sign(data), do: Phoenix.Token.sign(CrmWeb.Endpoint, @salt, data)
end
