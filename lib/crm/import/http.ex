defmodule Crm.Import.Http do
  @moduledoc """
  A provider API call with the account's access token, through the egress proxy
  (`Crm.Accounts.Providers.req/1`): the decoded body, or why there is none by its kind, never
  with what the provider answered. `:expired_cursor` is a provider saying the place an import
  kept is too old to go on from, which starts it again.
  """

  @type credentials :: (-> {:ok, String.t()} | {:error, term()})

  @doc "GETs `url` with `params` as the account's token."
  @spec get(credentials(), String.t(), keyword() | map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def get(credentials, url, params \\ [], headers \\ []) do
    with {:ok, token} <- credentials.(), do: request(token, url, params, headers)
  end

  defp request(token, url, params, headers) do
    case Req.get(Crm.Accounts.Providers.req(),
           url: url,
           params: params,
           auth: {:bearer, token},
           headers: headers
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, body}
      {:ok, %{status: status}} when status in [404, 410] -> {:error, :expired_cursor}
      {:ok, %{status: 401}} -> {:error, :unauthorized}
      {:ok, %{status: 429}} -> {:error, :rate_limited}
      {:ok, %{status: status}} -> {:error, {:http, status}}
      {:error, exception} -> {:error, {:unreachable, exception.__struct__}}
    end
  end
end
