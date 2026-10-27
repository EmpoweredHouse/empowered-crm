defmodule Crm.RuntimeConfigTest do
  # It sets the environment variables `config/runtime.exs` reads, which every test shares.
  use ExUnit.Case, async: false

  @server %{
    "PHX_SERVER" => "true",
    "DATABASE_URL" => "ecto://u:p@localhost/crm",
    "SECRET_KEY_BASE" => String.duplicate("k", 64),
    "PHX_HOST" => "crm.example.org",
    "EHOS_ISSUER" => "https://ehos.example.org",
    "EHOS_AUDIENCE" => "crm/prod",
    "PROVIDER_TOKEN_KEY" => "key",
    "GOOGLE_CLIENT_ID" => "g",
    "GOOGLE_CLIENT_SECRET" => "g",
    "MICROSOFT_CLIENT_ID" => "m",
    "MICROSOFT_CLIENT_SECRET" => "m"
  }

  defp read(env) do
    names = Map.keys(@server) ++ ["VAULT_MASTER_KEY"]
    saved = Map.new(names, &{&1, System.get_env(&1)})

    try do
      Enum.each(names, &System.delete_env/1)
      System.put_env(env)
      Config.Reader.read!("config/runtime.exs", env: :prod)
    after
      Enum.each(saved, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end
  end

  test "the server does not start without the vault's master key" do
    assert_raise System.EnvError, ~r/VAULT_MASTER_KEY/, fn -> read(@server) end
  end

  test "the migration and the seed, given none of the application's secrets, read the config" do
    assert read(Map.drop(@server, ["PHX_SERVER", "PROVIDER_TOKEN_KEY"]))
  end
end
