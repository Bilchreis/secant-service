defmodule SecantService.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        SecantServiceWeb.Telemetry,
        SecantService.Repo,
        {DNSCluster, query: Application.get_env(:secant_service, :dns_cluster_query) || :ignore},
        # Start the Finch HTTP client for sending emails
        {Phoenix.PubSub, name: SecantService.PubSub},
        {Finch, name: SecantService.Finch},
        {Registry, keys: :unique, name: Registry.NodeDBWriter},
        {Registry, keys: :unique, name: Registry.NodeValues},
        {Registry, keys: :unique, name: Registry.NodeServices},
        {Registry, keys: :unique, name: Registry.PlotCache},
        # the NodeDBWriters' writes, and loads of the system definitions directory
        {Task.Supervisor, name: SecantService.TaskSupervisor},
        # cache of the schema repositories that nodes list in `schemata`
        SecantService.Schemata,
        # after PubSub and the cache, which jobs due at boot use
        {Oban,
         AshOban.config(
           Application.fetch_env!(:secant_service, :ash_domains),
           Application.fetch_env!(:secant_service, Oban)
         )}
      ] ++
        systems_loader() ++
        [
          SecantClient.Supervisor,
          {SecantService.NodeSupervisor, []}
        ]

    # Tests start the NodeManager themselves (see SecantService.NodeCase)
    node_manager =
      if Application.get_env(:secant_service, :start_node_manager, true),
        do: [SecantService.NodeManager],
        else: []

    children =
      children ++
        node_manager ++
        [
          # Start to serve requests, typically the last entry
          SecantServiceWeb.Endpoint,
          {AshAuthentication.Supervisor, [otp_app: :secant_service]}
        ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: SecantService.Supervisor]
    result = Supervisor.start_link(children, opts)

    result
  end

  # Loads SECoP system definitions from SECANT_SYSTEMS_DIR, under a supervisor
  # of its own that is never restarted: a crash-looping loader stops watching
  # the directory but cannot restart the application and its node connections.
  defp systems_loader do
    case Application.get_env(:secant_service, :systems_dir) do
      nil -> []
      dir -> [SecantServiceWeb.Systems.Loader.supervisor_spec(dir: dir)]
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    SecantServiceWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
