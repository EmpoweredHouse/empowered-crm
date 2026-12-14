import Config
config :crm, CrmWeb.Health, server: false
config :crm, CrmWeb.RecordCommand, CrmWeb.RecordCommandMock
config :crm, CrmWeb.RecordQuery, CrmWeb.RecordQueryMock
config :ehos_contract, subscriptions: :manual

config :ehos_contract, EhosContract.Vault,
  keys: [{"test-1", "DVst/H+3lXwafoFmGgk7sWLF2TNFHfxDXZibd4Y3pIQ="}]

config :ehos_contract_auth, issuer: "https://ehos.test", audience: "crm/test", pin_keys: true
config :crm, Oban, testing: :manual

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :crm, Crm.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "crm_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :crm, CrmWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "xLza4Ez6akv9xIQEnzlJ+JXOfwNzr6ZGvI65Q+jf9kv5AojocURCKSOSHOo5/o0D",
  server: false

# In test we don't send emails
config :crm, Crm.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# The providers are stubbed (`Req.Test`), and their tokens sealed under a key of the tests' own.
config :crm, Crm.Accounts.Providers,
  req_options: [plug: {Req.Test, Crm.Accounts.Providers}],
  google: [client_id: "google-client", client_secret: "google-secret"],
  microsoft: [client_id: "microsoft-client", client_secret: "microsoft-secret"]

config :crm, Crm.Accounts.Tokens, key: "nTyf8KczWAxZQ4gn9xPXC5tY8WTAo8m2o6T0OWwOVeQ="

config :crm, Crm.Campaigns.Sender, mailer: Crm.Campaigns.TestMailer

config :crm, Crm.Metrics.Drafting, Crm.Metrics.DraftingMock

config :crm, Crm.Metrics.DraftingImpl,
  enabled: true,
  key: "synthetic",
  req_options: [plug: {Req.Test, Crm.Metrics.DraftingImpl}]
