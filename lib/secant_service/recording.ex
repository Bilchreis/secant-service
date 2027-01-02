defmodule SecantService.Recording do
  @moduledoc """
  The part of the service that records, as one group. Started by
  `SecantService.RecordingControl`.

  The nodes of the active sessions come first: the first sync of the NodeManager
  archives every active session whose node the client does not have. So the group does
  not start if one of them can't be started. Discovery comes last, and finds the known
  nodes running.

  In tests (`config :secant_service, start_node_manager: false`) the group is only the
  NodeSupervisor.
  """
  # RecordingControl starts it again
  use Supervisor, restart: :temporary

  alias SecantClient.NodeDiscover
  alias SecantService.KnownNodes
  alias SecantService.RecordingTracker

  def start_link(known_nodes) do
    Supervisor.start_link(__MODULE__, known_nodes, name: __MODULE__)
  end

  @doc "Whether the group connects to nodes by itself."
  def automatic?, do: Application.get_env(:secant_service, :start_node_manager, true)

  @doc """
  Whether nodes can be connected on request. Before the known ones have been started, one
  of them would be taken for a new node and lose its session.
  """
  def accepts_nodes?, do: Process.whereis(SecantService.NodeSupervisor) != nil

  @impl true
  def init(known_nodes) do
    RecordingTracker.new_period()

    children =
      if automatic?() do
        [
          %{id: :known_nodes, start: {__MODULE__, :start_known_nodes, [known_nodes]}},
          SecantService.NodeSupervisor,
          SecantService.NodeManager
        ] ++ discovery()
      else
        [SecantService.NodeSupervisor]
      end

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc false
  # a step in the start of the group, not a process
  def start_known_nodes(known_nodes) do
    with :ok <- KnownNodes.start(known_nodes), do: :ignore
  end

  defp discovery do
    if Application.get_env(:secant_client, :start_node_discover, true),
      do: [{NodeDiscover, &SecantClient.NodeSupervisor.start_child_from_discovery/3}],
      else: []
  end
end
