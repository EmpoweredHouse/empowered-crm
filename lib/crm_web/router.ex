defmodule CrmWeb.Router do
  use CrmWeb, :router

  pipeline :commands do
    plug :accepts, ["json"]
    plug EhOsContract.Auth.Plug
  end

  pipeline :signed_in do
    plug EhOsContract.Auth.Session
  end

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CrmWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/access", CrmWeb do
    pipe_through [:browser, :signed_in]

    get "/", AccessController, :show
  end

  # The CRM's pages, acting as the person signed in through EHOS (`CrmWeb.ContractCall`).
  scope "/", CrmWeb do
    pipe_through [:browser, :signed_in]

    get "/attachments/:id", AttachmentController, :download
    get "/settings/accounts/connect/:provider", OAuthController, :connect
    get "/settings/accounts/callback/:provider", OAuthController, :callback

    live_session :crm, on_mount: CrmWeb.Live.SignedIn do
      live "/companies", CompaniesLive
      live "/companies/:id", CompanyLive
      live "/people", PeopleLive
      live "/people/:id", PersonLive
      live "/opportunities", OpportunitiesLive
      live "/opportunities/board", OpportunityBoardLive
      live "/opportunities/:id", OpportunityLive
      live "/notes", NotesLive
      live "/notes/:id", NoteLive
      live "/tasks", TasksLive
      live "/tasks/:id", TaskLive
      live "/dashboards", DashboardsLive
      live "/dashboards/:id", DashboardLive
      live "/settings/accounts", AccountsSettingsLive
      live "/campaigns", CampaignsLive
      live "/campaigns/:id", CampaignLive
      live "/workflows", WorkflowsLive
      live "/workflows/:id", WorkflowLive
    end
  end

  # A workflow's webhook: a credential EHOS issued, as for `/api`.
  scope "/hooks", CrmWeb do
    pipe_through :commands

    post "/workflows/:id", WorkflowWebhookController, :trigger
  end

  scope "/api" do
    pipe_through :commands

    forward "/", EhOsContract.Plug,
      contracts: [
        Crm.Contracts.Companies,
        Crm.Contracts.People,
        Crm.Contracts.Opportunities,
        Crm.Contracts.Notes,
        Crm.Contracts.Tasks,
        Crm.Contracts.Timeline,
        Crm.Contracts.Accounts,
        Crm.Contracts.Messages,
        Crm.Contracts.Calendar,
        Crm.Contracts.Attachments,
        Crm.Contracts.Dashboards,
        Crm.Contracts.Campaigns,
        Crm.Contracts.Workflows
      ]
  end

  # The links in a campaign's message: public, no credential, each token signed for its delivery.
  scope "/c", CrmWeb do
    pipe_through :browser

    get "/o/:token", CampaignLinkController, :open
    get "/l/:token", CampaignLinkController, :click
    get "/u/:token", CampaignLinkController, :unsubscribe
    post "/u/:token", CampaignLinkController, :confirm
  end

  # In development there is no EHOS to sign in with: these take the place of its routes below,
  # and sign a browser in as `dev-member` (`CrmWeb.DevSignInController`).
  if Application.compile_env(:crm, :dev_routes) do
    scope "/auth/ehos", CrmWeb do
      pipe_through :browser

      get "/sign-in", DevSignInController, :create
      post "/sign-out", DevSignInController, :delete
    end
  end

  scope "/auth" do
    pipe_through :browser

    forward "/ehos", EhOsContract.Auth.SignIn.Router
  end

  scope "/", CrmWeb do
    pipe_through :browser

    get "/", PageController, :home
    live "/design-system", DesignSystemLive
  end

  # Other scopes may use custom stacks.
  # scope "/api", CrmWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:crm, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: CrmWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
