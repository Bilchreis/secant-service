defmodule SecantService.Application do
  @moduledoc false

  use Application

  alias SecantServiceWeb.Systems.Loader

  @impl true
  def start(_type, _args) do
    # of an earlier start in the same VM, which has given the lock back
    SecantService.RecordingLock.forget()

    children =
      [
        SecantServiceWeb.Telemetry,
        SecantService.Repo,
        {DNSCluster, query: Application.get_env(:secant_service, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: SecantService.PubSub},
        # whether this copy may record. Before all that stores, so on a stop
        # another copy can only take over once everything is stored
        SecantService.RecordingLock,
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
