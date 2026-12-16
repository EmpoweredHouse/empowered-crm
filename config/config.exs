# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :logger, translator_inspect_opts: [limit: 0, printable_limit: 0]
config :opentelemetry, traces_exporter: :none
config :crm, CrmWeb.Health, port: 4001
config :crm, CrmWeb.RecordCommand, CrmWeb.ContractCall
config :crm, CrmWeb.RecordQuery, CrmWeb.RecordQueryImpl

config :ehos_contract,
  applications: [:crm],
  repo: Crm.Repo,
  authorizer: Crm.Authorizer,
  supplier: Crm.Supplier

config :crm, Crm.Reporting.Client, Crm.Reporting.ClientImpl

config :crm, Oban,
  engine: Crm.ObanEngine,
  notifier: Oban.Notifiers.Postgres,
  queues: [default: 10, import: 5, campaigns: 1, workflows: 5, events: 10],
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       {"*/15 13-19 * * 1-5", Crm.Reporting.Refresh},
       {"0 0,6,12,20 * * *", Crm.Reporting.Refresh},
       {"*/5 * * * *", Crm.Import.Scheduler},
       {"* * * * *", Crm.Campaigns.Sender},
       {"* * * * *", Crm.Workflows.Triggers}
     ]}
  ],
  lifeline: [rescue_after: {2, :hours}],
  pruner: [max_age: {1, :day}],
  repo: Crm.Repo

config :crm,
  ecto_repos: [Crm.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :crm, CrmWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: CrmWeb.ErrorHTML, json: CrmWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Crm.PubSub,
  live_view: [signing_salt: "L+p73+DV"],
  # Percent encoding can triple the directory filter and search term in a GET.
  http: [
    port: 4000,
    http_1_options: [max_request_line_length: 16_384],
    http_2_options: [enabled: false]
  ]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :crm, Crm.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  crm: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  crm: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :phoenix,
       :filter_parameters,
       ~w(reference inputs_json steps_json lines_json evidence_json booking_id source_code amount currency revenue value_json custom_value password token name title body markdown due submission term q filter company record_ids definition workspace_view_id kind page brief tags rating account_context field description constraints key cursor choices formula advice proposal rate months)

# Campaigns send through EHOS's mail API; the tests give a stand-in.
config :crm, Crm.Campaigns.Sender, mailer: EhosContract.Auth.Mail, links: CrmWeb.CampaignLinks

if config_env() == :test do
  config :crm, Crm.Metrics.Drafting, Crm.Metrics.DraftingMock
  config :crm, Crm.Explanations.Runtime, Crm.Explanations.RuntimeMock
end

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
