defmodule SecantService.NodeSupervisor do
  @moduledoc "Starts and stops the services of each node (`SecantService.NodeServices`)."

  require Logger
  use DynamicSupervisor

  def start_link(init_arg) do
    DynamicSupervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end

  def start_child(node_db) do
    opts = %{
      node_db: node_db
    }

    result = DynamicSupervisor.start_child(__MODULE__, {SecantService.NodeServices, opts})

    # failures are logged by the caller (NodeManager)
    with {:ok, _pid} <- result do
      Logger.info(
        "Started services for #{node_db.equipment_id} at #{node_db.host}:#{node_db.port} (#{node_db.uuid})"
      )
    end

    result
  end

  def stop_node_services(node_id) do
    case get_services_pid(node_id) do
      nil ->
        Logger.debug("No services running for #{inspect(node_id)}")
        {:error, :not_found}

      pid ->
        Logger.info("Stopping services for #{inspect(node_id)}")
        DynamicSupervisor.terminate_child(__MODULE__, pid)
    end
  end

  @doc "Whether services run for a node (`{host, port}`) or a session (uuid)."
  def services_running?({_host, _port} = node_id), do: get_services_pid(node_id) != nil
  def services_running?(uuid), do: MapSet.member?(running_uuids(), uuid)

  @doc """
  The uuid of the session that the services of `node_id` record, nil without
  services. Never waits for a process of the node.
  """
  def running_uuid(node_id) do
    case Registry.lookup(Registry.NodeServices, node_id) do
      [{_pid, uuid}] -> uuid
      [] -> nil
    end
  end

  def get_services_pid(node_id) do
    case Registry.lookup(Registry.NodeServices, node_id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc "`{node_id, pid}` of the services of every node."
  def list_services do
    Registry.select(Registry.NodeServices, [{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
  end

  def list_node_id_services do
    Registry.select(Registry.NodeServices, [{{:"$1", :_, :_}, [], [:"$1"]}])
  end

  @doc "The uuids of all sessions with running services."
  def running_uuids do
    Registry.select(Registry.NodeServices, [{{:_, :_, :"$1"}, [], [:"$1"]}])
    |> MapSet.new()
  end
end

defmodule SecantService.NodeServices do
  use Supervisor
  require Logger

  @moduledoc """
  Supervises the processes for one session of a node: its current values, the
  live data of its plots, and the three that record (readings, recording spans,
  acquisition cycles). Each depends on those before it (`:rest_for_one`).

  The plot cache and the acquisition recorders run under a
  `SecantService.BackoffSupervisor`, so their crashes never restart the others.
  """

  def start_link(node_db) do
    Supervisor.start_link(__MODULE__, node_db,
      # the uuid is the entry's value: see NodeSupervisor.running_uuid/1
      name: {:via, Registry, {Registry.NodeServices, node_db.node_id, node_db.uuid}}
    )
  end

  @impl true
  def init(node_db) do
    Logger.debug("Initializing NodeServices for #{inspect(node_db.node_id)}")

    children = [
      {SecantService.NodeValues, node_db},
      {SecantService.BackoffSupervisor,
       child: {SecantService.PlotCache, node_db},
       label: "The plot cache of #{node_db.uuid}",
       min_pause: Application.get_env(:secant_service, :node_retry_interval, 2_000)},
      {SecantService.NodeDBWriter, node_db},

      # after the plot cache, which is told when recording stops
      {SecantService.RecordingTracker, node_db},
      {SecantService.AcquisitionRecorder, node_db}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  def child_spec(opts) do
    %{
      id: opts.node_db.uuid,
      start: {__MODULE__, :start_link, [opts.node_db]},
      type: :supervisor,
      restart: :transient,
      shutdown: :infinity
    }
  end
end
