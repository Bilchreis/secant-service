defmodule SecantService.Application do
  @moduledoc false

  use Application
  require Logger

  alias SecantService.BackoffSupervisor
  alias SecantServiceWeb.Systems.Loader

  @impl true
  def start(_type, _args) do
    warn_if_unencrypted()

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
          # what node connections and recording need, still without any node
          SecantService.NodeRuntime,
          # shared ETS cache of system-view tabs across all running nodes
          kept_running(SecantServiceWeb.SystemNav.Cache),
          # the systems spread over several nodes, assembled
          kept_running(SecantServiceWeb.DistributedSystems),
          SecantServiceWeb.Endpoint,
          {AshAuthentication.Supervisor, [otp_app: :secant_service]},
          # Connects to the nodes and records. After the web server: if that can't
          # start (port taken, no usable certificate), the service ends before it
          # has touched a node or a session, however often it is started again.
          SecantService.RecordingControl
        ]

    opts = [strategy: :one_for_one, name: SecantService.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Only pages need these, and can do without: however often one crashes, it
  # must not use up the restarts of this supervisor, which would end the
  # service and with it the recording.
  defp kept_running(child) do
    {BackoffSupervisor,
     child: child, min_pause: Application.get_env(:secant_service, :node_retry_interval, 2_000)}
  end

  defp warn_if_unencrypted do
    if Application.get_env(:secant_service, :https) == :off and
         Phoenix.Endpoint.server?(:secant_service, SecantServiceWeb.Endpoint) do
      Logger.warning(
        "HTTPS is off: pages and data are sent unencrypted. " <>
          "Remove HTTPS=off from the settings to turn it on."
      )
    end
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
