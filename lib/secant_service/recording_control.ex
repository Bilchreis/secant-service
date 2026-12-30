defmodule SecantService.RecordingControl do
  @moduledoc """
  Runs the recording group (`SecantService.Recording`) while this copy of the
  service may record (`SecantService.RecordingLock`), and starts it again when
  it has ended.

  It compares what should run with what runs: at its start, when the lock
  reports a change, and every 2 s. The group is started only once the active sessions could be read: without them
  the first sync of the NodeManager would archive every session.
  So with the database away recording waits, while the pages are served, and
  the application goes on.

  The group is a temporary child of a DynamicSupervisor
  (`SecantService.NodeRuntime`), so it outlives a crash of this process, and a
  group that gives up takes nothing else with it.

  While another copy records, neither the group nor any node of the client may
  run. The group is stopped first, which stores what it has received. Then the
  client is told to stop its nodes, so it forgets them, and that they are closed
  is said on `SecantService.Topics.node_services/0`, as `SecantService.NodeManager`
  would. Their sessions stay active: the other copy continues them.
  """
  use GenServer
  require Logger

  alias SecantService.KnownNodes
  alias SecantService.Recording
  alias SecantService.RecordingLock
  alias SecantService.Topics

  @supervisor SecantService.RecordingSupervisor
  # stopping a node can take seconds
  @stop_concurrency 10

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.recording_status())
    # `status`: what the last comparison found, to log only what is new
    {:ok, %{status: :starting}, {:continue, :compare}}
  end

  @impl true
  def handle_continue(:compare, state), do: handle_info(:compare, state)

  @impl true
  def handle_info(:compare, state) do
    Process.send_after(self(), :compare, interval())
    {:noreply, compare(state)}
  end

  def handle_info(:recording_status, state), do: {:noreply, compare(state)}
  def handle_info(_msg, state), do: {:noreply, state}

  defp compare(state) do
    group = Process.whereis(Recording)

    cond do
      not RecordingLock.may_record?() ->
        stop_recording(group)
        %{state | status: :waiting}

      group != nil ->
        %{state | status: :running}

      true ->
        if state.status == :running, do: Logger.warning("Recording has ended, starting it again")
        started(start_recording(), state)
    end
  end

  # Also without a group: a page may have connected a node just now
  defp stop_recording(group) do
    if group do
      Logger.warning("Another copy of the service records, stopping")
      # without a time limit: the writers store what they have
      DynamicSupervisor.terminate_child(@supervisor, group)
    end

    SecantClient.NodeSupervisor.remembered()
    |> Task.async_stream(&stop_node/1,
      max_concurrency: @stop_concurrency,
      ordered: false,
      timeout: :infinity
    )
    |> Stream.run()
  end

  defp stop_node(node_id) do
    try do
      SecantClient.NodeServices.stop(node_id)
    catch
      # it went down by itself at the same time
      :exit, _reason -> :ok
    end

    for message <- [{:node_services_stopped, node_id}, {:node_closed, node_id}],
        do: Phoenix.PubSub.broadcast(SecantService.PubSub, Topics.node_services(), message)
  end

  defp started(:ok, state) do
    Logger.info("Recording started")
    %{state | status: :running}
  end

  defp started({:error, reason}, state) do
    Logger.log(
      if(state.status == :failing, do: :debug, else: :error),
      "Recording could not be started, trying again every #{interval()} ms: " <>
        inspect(reason, limit: 20, printable_limit: 1_000)
    )

    %{state | status: :failing}
  end

  defp start_recording do
    with {:ok, known_nodes} <- known_nodes(),
         {:ok, _pid} <- DynamicSupervisor.start_child(@supervisor, {Recording, known_nodes}) do
      :ok
    end
  end

  defp known_nodes, do: if(Recording.automatic?(), do: KnownNodes.read(), else: {:ok, []})

  defp interval, do: Application.get_env(:secant_service, :recording_control_interval, 2_000)
end
