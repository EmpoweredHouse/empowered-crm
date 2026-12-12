defmodule Crm.Accounts.Providers do
  @moduledoc """
  Google's and Microsoft's OAuth, as the CRM signs a member's mailbox and calendar in: the page
  the browser is sent to, the code exchanged for tokens, a refresh token renewed, and the
  address the tokens belong to. Every call goes through EHOS's egress proxy
  (`EhosContract.Auth.Egress`), to the hosts `ehos.yaml` names. The clients' ids and secrets are
  EHOS secrets, read in `config/runtime.exs`.
  """

  @google %{
    authorize: "https://accounts.google.com/o/oauth2/v2/auth",
    token: "https://oauth2.googleapis.com/token",
    whoami: "https://www.googleapis.com/oauth2/v3/userinfo",
    scope:
      "openid email https://www.googleapis.com/auth/gmail.readonly " <>
        "https://www.googleapis.com/auth/calendar.readonly",
    extra: %{access_type: "offline", prompt: "consent"}
  }

  @microsoft %{
    authorize: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
    token: "https://login.microsoftonline.com/common/oauth2/v2.0/token",
    whoami: "https://graph.microsoft.com/v1.0/me",
    scope: "openid email offline_access User.Read Mail.Read Calendars.Read",
    extra: %{prompt: "select_account"}
  }

  @doc "The providers an account is connected at."
  def providers, do: [:google, :microsoft]

  @doc "Whether the provider's OAuth client is configured."
  @spec configured?(atom()) :: boolean()
  def configured?(provider), do: client(provider)[:client_id] not in [nil, ""]

  @doc """
  Where the browser signs in at the provider: a URL with `state` and the PKCE challenge of
  `verifier`, coming back to `redirect_uri`.
  """
  @spec authorize_url(atom(), String.t(), String.t(), String.t()) :: String.t()
  def authorize_url(provider, state, verifier, redirect_uri) do
    spec = spec(provider)

    query =
      Map.merge(spec.extra, %{
        client_id: client(provider)[:client_id],
        redirect_uri: redirect_uri,
        response_type: "code",
        scope: spec.scope,
        state: state,
        code_challenge: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false),
        code_challenge_method: "S256"
      })

    spec.authorize <> "?" <> URI.encode_query(query)
  end

  @doc "A new PKCE verifier."
  def verifier, do: Base.url_encode64(:crypto.strong_rand_bytes(48), padding: false)

  @doc "Exchanges the code the provider returned for tokens and the address they are for."
  @spec exchange(atom(), String.t(), String.t(), String.t(), (-> tuple())) ::
          {:ok, %{handle: String.t(), tokens: map()}} | {:error, term()}
  def exchange(provider, code, verifier, redirect_uri, check) do
    form = %{
      grant_type: "authorization_code",
      code: code,
      code_verifier: verifier,
      redirect_uri: redirect_uri
    }

    with {:ok, _, _} <- check.(),
         {:ok, tokens} <- token(provider, form),
         {:ok, _, _} <- check.(),
         {:ok, handle} <- whoami(provider, tokens.access_token) do
      {:ok, %{handle: handle, tokens: tokens}}
    end
  end

  @doc "Renews an access token with the refresh token."
  @spec refresh(atom(), String.t()) :: {:ok, map()} | {:error, term()}
  def refresh(provider, refresh_token),
    do: token(provider, %{grant_type: "refresh_token", refresh_token: refresh_token})

  defp token(provider, form) do
    form =
      Map.merge(form, %{
        client_id: client(provider)[:client_id],
        client_secret: client(provider)[:client_secret]
      })

    case Req.post(req(), url: spec(provider).token, form: form) do
      {:ok, %{status: 200, body: %{"access_token" => access} = body}} ->
        tokens = %{
          access_token: access,
          expires_at: DateTime.add(DateTime.utc_now(), body["expires_in"] || 3600)
        }

        {:ok,
         if(body["refresh_token"],
           do: Map.put(tokens, :refresh_token, body["refresh_token"]),
           else: tokens
         )}

      {:ok, %{status: status}} ->
        {:error, {:token_refused, status}}

      {:error, exception} ->
        {:error, {:unreachable, exception.__struct__}}
    end
  end

  defp whoami(provider, access_token) do
    case Req.get(req(), url: spec(provider).whoami, auth: {:bearer, access_token}) do
      {:ok, %{status: 200, body: body}} ->
        case body["email"] || body["mail"] || body["userPrincipalName"] do
          email when is_binary(email) -> {:ok, String.downcase(email)}
          _none -> {:error, :no_address}
        end

      {:ok, %{status: status}} ->
        {:error, {:whoami_refused, status}}

      {:error, exception} ->
        {:error, {:unreachable, exception.__struct__}}
    end
  end

  @doc "A client for the provider's APIs, through the egress proxy."
  @spec req(keyword()) :: Req.Request.t()
  def req(options \\ []) do
    :crm
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:req_options, [])
    |> Keyword.merge(retry: false, redirect: false)
    |> Keyword.merge(options)
    |> Req.new()
    |> EhosContract.Auth.Egress.attach()
  end

  defp spec(:google), do: @google
  defp spec(:microsoft), do: @microsoft

  defp client(provider),
    do: Application.get_env(:crm, __MODULE__, []) |> Keyword.get(provider, [])
end
