defmodule SecantService.Application do
  @moduledoc false

  use Application

  alias SecantService.StartCheck
  alias SecantServiceWeb.Systems.Loader

  @impl true
  def start(_type, _args) do
    with :ok <- check_web_server(), do: start_children()
  end

  # before the first child, so a service that can't serve its pages doesn't
  # connect to the nodes; not for a release command or `mix run`
  defp check_web_server do
    if Phoenix.Endpoint.server?(:secant_service, SecantServiceWeb.Endpoint) do
      StartCheck.run(
        Application.get_env(:secant_service, SecantServiceWeb.Endpoint, []),
        Application.get_env(:secant_service, :https)
      )
    else
      :ok
    end
  end

  defp start_children do
    children =
      [
        SecantServiceWeb.Telemetry,
        SecantService.Repo,
        {DNSCluster, query: Application.get_env(:secant_service, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: SecantService.PubSub},
        {Finch, name: SecantService.Finch},
        # the NodeDBWriters' writes, finaliser joins, and loads of the system definitions directory
        {Task.Supervisor, name: SecantService.TaskSupervisor},
        # cycles currently being polled by an incremental acquisition recorder
        {Registry, keys: :unique, name: Registry.AcquisitionPolling},
        # joins incremental acquisition chunks into channel data outside NodeRuntime
        SecantService.AcquisitionRecorder.Finaliser,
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
          # node connections and recording, restarted together
          SecantService.NodeRuntime,
          # shared ETS cache of system-view tabs across all running nodes
          SecantServiceWeb.SystemNav.Cache,
          # the systems spread over several nodes, assembled
          SecantServiceWeb.DistributedSystems,
          SecantServiceWeb.Endpoint,
          {AshAuthentication.Supervisor, [otp_app: :secant_service]}
        ]

    opts = [strategy: :one_for_one, name: SecantService.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Loads SECoP system definitions from SECANT_SYSTEMS_DIR under its own
  # supervisor so a crash-looping loader never restarts node connections.
  defp systems_loader do
    case Application.get_env(:secant_service, :systems_dir) do
      nil -> []
      dir -> [Loader.supervisor_spec(dir: dir)]
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    SecantServiceWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
