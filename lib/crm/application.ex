defmodule Crm.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Crm.LogRedaction: a crashed process's report keeps out what it held.
    Crm.LogRedaction.install()
    # eh-os D-93: a trace of each request and query, sent where EHOS says, if it says.
    OpentelemetryBandit.setup(public_endpoint: true)
    OpentelemetryPhoenix.setup(adapter: :bandit)
    OpentelemetryEcto.setup([:crm, :repo])

    children = [
      CrmWeb.Telemetry,
      CrmWeb.DirectorySnapshots,
      Crm.Repo,
      {Oban, Application.fetch_env!(:crm, Oban)},
      EhosContract,
      {EhosContract.Auth, Application.get_env(:crm, EhosContract.Auth, [])},
      {EhosContract.Auth.Development,
       Application.get_env(:crm, EhosContract.Auth.Development, [])},
      {Crm.SignIn, Application.get_env(:crm, EhosContract.Auth.SignIn, [])},
      # The application's own credential at EHOS, which campaigns send mail with; only where
      # EHOS gives the workload a key, since it refuses to start without one.
      workload(),
      CrmWeb.Health,
      {DNSCluster, query: Application.get_env(:crm, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Crm.PubSub},
      # Start a worker by calling: Crm.Worker.start_link(arg)
      # {Crm.Worker, arg},
      # Start to serve requests, typically the last entry
      CrmWeb.Endpoint
    ]

    children = Enum.reject(children, &is_nil/1)

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Crm.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp workload do
    if Application.get_env(:ehos_contract_auth, :workload),
      do: {EhosContract.Auth.Workload, Application.get_env(:crm, EhosContract.Auth.Workload, [])}
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CrmWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
