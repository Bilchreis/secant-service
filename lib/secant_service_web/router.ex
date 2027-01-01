defmodule SecantServiceWeb.Router do
  use SecantServiceWeb, :router

  use AshAuthentication.Phoenix.Router

  import AshAuthentication.Plug.Helpers

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {SecantServiceWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :load_from_session
  end

  pipeline :api do
    plug :accepts, ["json"]

    plug AshAuthentication.Strategy.ApiKey.Plug,
      resource: SecantService.Accounts.User,
      # if you want to require an api key to be supplied, set `required?` to true
      required?: false

    plug :load_from_bearer
    plug :set_actor, :user
  end

  scope "/", SecantServiceWeb do
    pipe_through :browser

    ash_authentication_live_session :authenticated_routes do
    end
  end

  scope "/", SecantServiceWeb do
    pipe_through :browser

    get "/", PageController, :home
    live "/dashboard", DashboardLive.Index, :index
    live "/browse", DataBrowserLive.Index, :index
    live "/browse/systems", SystemRecordingsLive.Index, :index
    live "/browse/node/:uuid", NodeBrowserLive.Index, :index
    live "/browse/node/:uuid/systems/:local_name", NodeBrowserLive.System, :show
    live "/systems", SystemsLive.Index, :index
    live "/systems/:node/:local_name", SystemsLive.Show, :show
    live "/distributed/:path", SystemsLive.Show, :distributed
    live "/distributed/:path/history", NodeBrowserLive.System, :distributed
    get "/export/parameter/:id", ExportController, :parameter
    get "/export/node/:uuid", ExportController, :node
    get "/export/node/:uuid/ophyd", ExportController, :ophyd
    auth_routes AuthController, SecantService.Accounts.User, path: "/auth"
    sign_out_route AuthController
  end

  if Application.compile_env(:secant_service, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard",
        metrics: SecantServiceWeb.Telemetry,
        additional_pages: [
          flame_on: FlameOn.DashboardPage
        ]

      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  if Application.compile_env(:secant_service, :dev_routes) do
    import AshAdmin.Router

    scope "/admin" do
      pipe_through :browser

      ash_admin "/"
    end
  end
end
