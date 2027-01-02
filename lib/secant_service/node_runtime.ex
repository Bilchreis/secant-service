defmodule SecantService.NodeRuntime do
  @moduledoc """
  Everything that connects to nodes and records them, under one supervisor:
  `secant_client`, the registries of the per-node services, and the recording
  group (`SecantService.Recording`). `SecantService.RecordingControl` starts
  that group, from outside: only once the web server runs.

  The client is started without nodes and without discovery. Both come with the
  recording group. The client and the registries are always there, as the pages
  read them.

  These processes depend on each other in this order. The services of a node
  are registered in the registries and subscribed to the client's PubSub, and
  both link their entries: when a registry or the PubSub dies, every process
  registered there dies with it and cannot start again before it is back.
  Directly under the application supervisor that burned its three restarts in
  a few milliseconds and stopped the whole application, the web interface
  included.

  Here the strategy is `:rest_for_one`: what comes after a child that died is
  restarted with it, in order. And when the restarts still come too fast, only
  this supervisor is restarted by the application: connections and recording
  start over, everything else keeps running.

  A restart of this supervisor first waits for the previous run to be gone.
  A supervisor below that was killed (not stopped) leaves its children behind
  for a moment, still holding their names; started right away, their
  replacements would fail with `:already_started` again and again, and those
  failures would use up the restarts of the application instead.
  """
  use Supervisor

  alias SecantService.RecordingTracker

  # The named processes below, in start order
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
  @wait_for_previous_run 4_000
  # for what the processes above own themselves (partitions, tables)
  @settle 100

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    wait_for_previous_run()
    # the table of the run is ours, so it is gone when we are
    RecordingTracker.new_run()

    children = [
      # connections to the nodes, their value tables and the client's PubSub
      {SecantClient.Supervisor, discover: false},
      {Registry, keys: :unique, name: Registry.NodeDBWriter},
      {Registry, keys: :unique, name: Registry.NodeValues},
      {Registry, keys: :unique, name: Registry.NodeServices},
      {Registry, keys: :unique, name: Registry.PlotCache},
      # cycles being polled by an incremental acquisition recorder
      {Registry, keys: :unique, name: Registry.AcquisitionPolling},
      # holds the recording group
      {DynamicSupervisor, name: SecantService.RecordingSupervisor}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  # Nothing to wait for the first time: the application is starting.
  defp wait_for_previous_run do
    if :persistent_term.get(__MODULE__, false) do
      deadline = System.monotonic_time(:millisecond) + @wait_for_previous_run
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
