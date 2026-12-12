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
    scope: "openid profile email offline_access User.Read Mail.Read Calendars.Read",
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
          {:ok, %{handle: String.t(), tokens: map(), sources: map()}} | {:error, term()}
  def exchange(provider, code, verifier, redirect_uri, check) do
    form = %{
      grant_type: "authorization_code",
      code: code,
      code_verifier: verifier,
      redirect_uri: redirect_uri
    }

    with {:ok, _, _} <- check.(),
         {:ok, tokens} <- token(provider, form),
         {:ok, handle, sources} <- resources(provider, tokens, check) do
      {:ok, %{handle: handle, tokens: Map.delete(tokens, :id_token), sources: sources}}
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
      {:ok, %{status: 200, body: %{"access_token" => access} = body}}
      when is_binary(access) and access != "" ->
        tokens = %{
          access_token: access,
          id_token: body["id_token"],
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

  # "me" and "primary" are the exact resources the import reads. Gmail has
  # no separate mailbox UUID. Bind its authenticated profile to the stable sub,
  # never to a mutable address. A calendar also needs the primary entry.
  defp resources(:google, tokens, check) do
    get = reader(tokens, check)

    with {:ok, %{"sub" => sub, "email_verified" => true, "email" => email}} <-
           get.(@google.whoami),
         {:ok, %{"emailAddress" => mailbox}} <-
           get.("https://gmail.googleapis.com/gmail/v1/users/me/profile"),
         {:ok, %{"primary" => true, "accessRole" => "owner", "id" => calendar}} <-
           get.("https://www.googleapis.com/calendar/v3/users/me/calendarList/primary"),
         true <- Enum.all?([sub, email, mailbox, calendar], &present?/1),
         handle = String.downcase(email),
         true <- handle == String.downcase(mailbox) do
      {:ok, handle,
       %{
         issuer: "https://accounts.google.com",
         mail: Jason.encode!([sub]),
         calendar: Jason.encode!([sub, calendar])
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_resource}
    end
  end

  defp resources(:microsoft, tokens, check) do
    get = reader(tokens, check)

    with {:ok, %{"id" => object} = profile} <- get.(@microsoft.whoami),
         {:ok, issuer} <- tenant(tokens.id_token, object),
         {:ok, %{"id" => inbox}} <- get.(@microsoft.whoami <> "/mailFolders/inbox"),
         {:ok, %{"id" => sent}} <- get.(@microsoft.whoami <> "/mailFolders/sentitems"),
         {:ok, %{"isDefaultCalendar" => true, "id" => calendar}} <-
           get.(@microsoft.whoami <> "/calendar"),
         address = profile["mail"] || profile["userPrincipalName"],
         true <-
           Enum.all?([object, address, inbox, sent, calendar], &present?/1) and inbox != sent do
      {:ok, String.downcase(address),
       %{
         issuer: issuer,
         mail: Jason.encode!([object, inbox, sent]),
         calendar: Jason.encode!([object, calendar])
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_resource}
    end
  end

  # Only an ID token received directly from the fixed TLS token endpoint
  # in this code exchange (OIDC Core 3.1.3.7). Never accept one from a caller.
  defp tenant(token, object) when is_binary(token) do
    with [header, payload, signature] when signature != "" <- String.split(token, "."),
         {:ok, metadata} <- Base.url_decode64(header, padding: false),
         {:ok, %{"alg" => "RS256"}} <- Jason.decode(metadata),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok,
          %{"oid" => ^object, "tid" => tid, "iss" => issuer, "aud" => audience, "exp" => exp}} <-
           Jason.decode(json),
         {:ok, ^tid} <- Ecto.UUID.cast(tid),
         true <- issuer == "https://login.microsoftonline.com/" <> tid <> "/v2.0",
         true <- present?(audience) and audience == client(:microsoft)[:client_id],
         true <- is_integer(exp) and exp > System.system_time(:second) do
      {:ok, issuer}
    else
      _ -> {:error, :invalid_issuer}
    end
  end

  defp tenant(_, _), do: {:error, :invalid_issuer}

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp reader(tokens, check) do
    fn url ->
      with {:ok, _, _} <- check.(),
           {:ok, %{status: 200, body: body}} when is_map(body) <-
             Req.get(req(), url: url, auth: {:bearer, tokens.access_token}) do
        {:ok, body}
      else
        {:error, :stale_connection} = stale -> stale
        _ -> {:error, :resource_unavailable}
      end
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
