defmodule Crm.ProviderFixture do
  @moduledoc "Synthetic OAuth resources available only through the provider test plug."

  @tenant "00000000-0000-4000-8000-000000000001"
  @spec bind(String.t(), atom()) :: :ok
  def bind(id, provider) do
    {:ok, account} = Crm.Accounts.Active.fetch(id)

    sources =
      case provider do
        :google ->
          %{issuer: "https://accounts.google.com", mail: Jason.encode!([id])}

        :microsoft ->
          %{
            issuer: "https://login.microsoftonline.com/#{@tenant}/v2.0",
            mail: Jason.encode!([id, "inbox-#{id}", "sent-#{id}"])
          }
      end

    Crm.Accounts.Sources.install(
      id,
      account.owner_id,
      provider,
      Map.put(sources, :calendar, Jason.encode!([id, "calendar-#{id}"])),
      false
    )
  end

  @spec stub(String.t(), String.t(), map(), String.t()) :: :ok
  def stub(address, source, overrides \\ %{}, tid \\ @tenant) do
    encode = fn value -> Base.url_encode64(Jason.encode!(value), padding: false) end

    claims = %{
      "tid" => tid,
      "oid" => source,
      "aud" => "microsoft-client",
      "exp" => 4_102_444_800,
      "iss" => "https://login.microsoftonline.com/#{tid}/v2.0"
    }

    token = encode.(%{"alg" => "RS256"}) <> "." <> encode.(claims) <> ".fixture"

    responses =
      %{
        "/oauth2/v3/userinfo" => %{"email" => address, "sub" => source, "email_verified" => true},
        "/gmail/v1/users/me/profile" => %{"emailAddress" => address},
        "/calendar/v3/users/me/calendarList/primary" => %{
          "id" => "calendar-" <> source,
          "primary" => true,
          "accessRole" => "owner"
        },
        "/v1.0/me" => %{"mail" => address, "id" => source},
        "/v1.0/me/mailFolders/inbox" => %{"id" => "inbox-" <> source},
        "/v1.0/me/mailFolders/sentitems" => %{"id" => "sent-" <> source},
        "/v1.0/me/calendar" => %{"id" => "calendar-" <> source, "isDefaultCalendar" => true},
        "/token" => %{
          "access_token" => "synthetic",
          "refresh_token" => "synthetic",
          "id_token" => token
        }
      }
      |> Map.merge(overrides)

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      path =
        if String.ends_with?(conn.request_path, "/token"), do: "/token", else: conn.request_path

      Req.Test.json(conn, Map.fetch!(responses, path))
    end)

    :ok
  end
end
