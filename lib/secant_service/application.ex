defmodule SecantService.Application do
  @moduledoc false

  use Application
  require Logger

  alias SecantServiceWeb.Systems.Loader

  @impl true
  def start(_type, _args) do
    server? = Phoenix.Endpoint.server?(:secant_service, SecantServiceWeb.Endpoint)
    endpoint = Application.get_env(:secant_service, SecantServiceWeb.Endpoint, [])

    with :ok <- if(server?, do: port_free(endpoint[:http] || []), else: :ok),
         do: start_children()
  end

  @doc false
  # The web server starts last, so a service started a second time by mistake
  # would connect to the nodes of the first, and record into its sessions, before
  # it fails because the port is taken. Any other error is left to the web server.
  def port_free(http) do
    ip = Keyword.get(http, :ip, {0, 0, 0, 0})
    family = if tuple_size(ip) == 8, do: :inet6, else: :inet

    # as the web server does: the port of one that has just ended is free
    case :gen_tcp.listen(http[:port] || 0, [family, ip: ip, reuseaddr: true]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)

      {:error, :eaddrinuse} ->
        Logger.error("Port #{http[:port]} is in use. Is the service running already?")
        {:error, {:port_in_use, http[:port]}}

      {:error, _reason} ->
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
