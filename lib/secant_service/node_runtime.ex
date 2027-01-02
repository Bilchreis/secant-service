defmodule SecantService.NodeRuntime do
  @moduledoc """
  Everything that connects to nodes and records them, under one supervisor:
  `secant_client`, the registries of the per-node services, and the supervisor of
  the recording group (`SecantService.Recording`), which
  `SecantService.RecordingControl` starts later.

  The registries and the client's PubSub are linked to what is registered with
  them: when one dies, all that comes after it has to start again, in this order
  (`:rest_for_one`). A supervisor of their own keeps those restarts from using up
  the ones of the application, which would stop the web interface as well.
  """
  use Supervisor

  alias SecantService.RecordingTracker

  # the named processes below, in start order
  @names [
    SecantClient.Supervisor,
    SecantService.ClientEvents.pubsub(),
    SecantClient.Registry.TcpConnection,
    SecantClient.Registry.NodeStatem,
    SecantClient.Registry.NodeServices,
    SecantClient.NodeSupervisor,
    Registry.NodeDBWriter,
    Registry.NodeValues,
    Registry.NodeServices,
    Registry.PlotCache,
    Registry.AcquisitionPolling,
    SecantService.RecordingSupervisor,
    SecantService.Recording,
    SecantService.NodeSupervisor
  ]
  @wait_for_previous_runtime 4_000
  # for the partitions and tables of these processes, which have no names here
  @settle 100

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    wait_for_previous_runtime()
    # the table of the recording period is ours, so it is gone when we are
    RecordingTracker.new_period()

    children = [
      # nodes and discovery come with the recording group
      {SecantClient.Supervisor, discover: false},
      {Registry, keys: :unique, name: Registry.NodeDBWriter},
      {Registry, keys: :unique, name: Registry.NodeValues},
      {Registry, keys: :unique, name: Registry.NodeServices},
      {Registry, keys: :unique, name: Registry.PlotCache},
      # the cycles that an incremental acquisition recorder polls
      {Registry, keys: :unique, name: Registry.AcquisitionPolling},
      {DynamicSupervisor, name: SecantService.RecordingSupervisor}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  # A killed supervisor leaves its children behind for a moment, with their names.
  # Replacements started right away fail with `:already_started` until the restarts
  # of the application are used up.
  defp wait_for_previous_runtime do
    if :persistent_term.get(__MODULE__, false) do
      deadline = System.monotonic_time(:millisecond) + @wait_for_previous_runtime
      wait_until_gone(deadline)
      Process.sleep(@settle)
    else
      :persistent_term.put(__MODULE__, true)
    end
  end

  defp wait_until_gone(deadline) do
    if Enum.any?(@names, &Process.whereis/1) and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(10)
      wait_until_gone(deadline)
    end
  end
end
