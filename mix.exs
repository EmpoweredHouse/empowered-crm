defmodule Crm.MixProject do
  use Mix.Project

  def project do
    [
      app: :crm,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers() ++ [:eh_os_contract],
      listeners: [Phoenix.CodeReloader],
      releases: [crm: [applications: [opentelemetry: :temporary]]]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Crm.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:hammox, "~> 1.0", only: :test},
      {:ex_machina, "~> 2.8", only: :test},
      {:ehos_design, "~> 0.4.1",
       github: "EmpoweredHouse/ehos-tools",
       sparse: "packages/ehos_design",
       ref: "cc5610bdb1038192d0a64efa0718a2ee9f9cd988"},
      {:opentelemetry_exporter, "~> 1.11"},
      {:opentelemetry, "~> 1.7"},
      {:opentelemetry_api, "~> 1.5"},
      {:opentelemetry_bandit, "~> 0.3.0"},
      {:opentelemetry_phoenix, "~> 2.0"},
      {:opentelemetry_ecto, "~> 1.2"},
      {:logger_json, "~> 7.0"},
      {:eh_os_contract_auth, "~> 0.12.0",
       github: "EmpoweredHouse/eh-os-contract",
       sparse: "packages/eh_os_contract_auth",
       ref: "412f0cfac338a417c6868cd842d4e0d70adbe16b"},
      {:eh_os_contract, "~> 0.14.0",
       github: "EmpoweredHouse/eh-os-contract",
       sparse: "packages/eh_os_contract",
       ref: "412f0cfac338a417c6868cd842d4e0d70adbe16b",
       override: true},
      {:oban, "~> 2.20"},
      {:ehos_app, "== 0.33.0",
       github: "EmpoweredHouse/ehos-tools",
       sparse: "packages/ehos_app",
       ref: "7d7d3925d271c7069fcf50c07b205385d59f628d",
       only: :dev,
       runtime: false},
      {:igniter, "~> 0.6", only: [:dev, :test]},
      {:phoenix, "~> 1.8.14"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui",
       tag: "v5.5.20",
       sparse: "packages/bundle",
       app: false,
       compile: false,
       depth: 1},
      {:swoosh, "~> 1.16"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind crm", "esbuild crm"],
      "assets.deploy": [
        "tailwind crm --minify",
        "esbuild crm --minify",
        "phx.digest"
      ],
      precommit: [
        &hex_audit/1,
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "test --warnings-as-errors",
        "eh_os_contract.check",
        "eh_os_contract.schema --check"
      ]
    ]
  end

  # `mix hex.audit`, first in `precommit`, as a process of its own: run as a task of the alias,
  # it is not found after `compile`, and a finding does not stop the steps after it. Hex before
  # 2.6 passed an audit whose registry fetch failed, without checking the package, and before 2.5
  # audited retirements alone. The environment is passed on, since `preferred_envs` sets the
  # alias's but does not export it.
  defp hex_audit(_args) do
    Application.load(:hex)
    hex = to_string(Application.spec(:hex, :vsn) || "0.0.0")

    if Version.match?(hex, "< 2.6.0") do
      Mix.raise(
        "mix hex.audit needs Hex 2.6.0 or later, and this is #{hex}: run mix local.hex --force"
      )
    end

    case Mix.shell().cmd("mix hex.audit", env: [{"MIX_ENV", to_string(Mix.env())}]) do
      0 ->
        :ok

      status ->
        Mix.raise("mix hex.audit exited with #{status}: see TESTING.md, Dependency advisories",
          exit_status: status
        )
    end
  end
end
