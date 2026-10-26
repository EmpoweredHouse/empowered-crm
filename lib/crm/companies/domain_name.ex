defmodule Crm.Companies.DomainName do
  @moduledoc """
  A company's domain as two companies are compared by: the host of its primary link, in lower
  case, without a scheme, a `www.`, a path or a port. `https://www.Airbnb.com/about` and
  `airbnb.com` are one domain.
  """

  @doc "The domain of `links`, the company's `domain_name`, or nil when it has none."
  @spec of(map() | nil) :: String.t() | nil
  def of(%{primary_link_url: url}) when is_binary(url), do: normalize(url)
  def of(_links), do: nil

  @doc "The domain `url` names, or nil when it names none."
  @spec normalize(String.t()) :: String.t() | nil
  def normalize(url) do
    url = url |> String.trim() |> String.downcase()
    url = if String.contains?(url, "://"), do: url, else: "http://" <> url

    case URI.parse(url).host do
      host when host in [nil, ""] -> nil
      "www." <> host -> host
      host -> host
    end
  end
end
