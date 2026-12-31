defmodule SecantService.RecordingControl do
  @moduledoc """
  Starts the recording group (`SecantService.Recording`) and starts it again
  when it has ended.

  It compares what should run with what runs, at its start and then every 2 s.
  The group is started only once the active sessions could be read: without them
  the first sync of the NodeManager would archive every session.
  So with the database away recording waits, while the pages are served, and
  the application goes on.

  The group is a temporary child of a DynamicSupervisor
  (`SecantService.NodeRuntime`), so it outlives a crash of this process, and a
  group that gives up takes nothing else with it.

  The application starts this process last, after the web server. So a service
  that can't serve its pages ends before it has connected to a node.
  """
  use GenServer
  require Logger

  alias SecantService.KnownNodes
  alias SecantService.Recording

  @supervisor SecantService.RecordingSupervisor

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    # `status`: what the last comparison found, to log only what is new
    {:ok, %{status: :starting}, {:continue, :compare}}
  end

  @impl true
  def handle_continue(:compare, state), do: {:noreply, compare(state)}

  @impl true
  def handle_info(:compare, state), do: {:noreply, compare(state)}
  def handle_info(_msg, state), do: {:noreply, state}

  defp compare(state) do
    Process.send_after(self(), :compare, interval())

    cond do
      Process.whereis(Recording) ->
        %{state | status: :running}

      # the node runtime is being restarted
      Process.whereis(@supervisor) == nil ->
        state

      true ->
        if state.status == :running, do: Logger.warning("Recording has ended, starting it again")
        started(start_recording(), state)
    end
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
  catch
    # the supervisor has ended in between: again with the next comparison
    :exit, reason -> {:error, reason}
  end

  defp known_nodes, do: if(Recording.automatic?(), do: KnownNodes.read(), else: {:ok, []})

  defp interval, do: Application.get_env(:secant_service, :recording_control_interval, 2_000)
end
