defmodule SecantService.Recording do
  @moduledoc """
  The part of the service that records, as one group. `SecantService.RecordingControl`
  starts it, with what `SecantService.KnownNodes.read/0` returned.

  In start order:

    1. the nodes of the active sessions are started in `secant_client`
    2. `SecantService.NodeSupervisor` and `SecantService.NodeManager`. The first
       sync of the NodeManager archives every active session whose node the
       client does not have, so all of them have to be there by then: if one
       can't be started, the group does not start
    3. discovery, which then finds the known nodes running. Not started with
       `config :secant_client, start_node_discover: false`

  With `config :secant_service, start_node_manager: false`, as in tests, the
  group is only the NodeSupervisor.

  Every start is a new run for the recording spans, see
  `SecantService.RecordingTracker.new_run/0`.
  """
  # RecordingControl starts it again
  use Supervisor, restart: :temporary

  alias SecantClient.NodeDiscover
  alias SecantService.KnownNodes
  alias SecantService.RecordingTracker

  def start_link(known_nodes) do
    Supervisor.start_link(__MODULE__, known_nodes, name: __MODULE__)
  end

  @doc "Whether the group connects to nodes by itself, and not only on request."
  def automatic?, do: Application.get_env(:secant_service, :start_node_manager, true)

  @doc """
  Whether nodes can be connected on request: the known ones have been started,
  so one of them is not taken for a new node and keeps its session.
  """
  def accepts_nodes?, do: Process.whereis(SecantService.NodeSupervisor) != nil

  @impl true
  def init(known_nodes) do
    RecordingTracker.new_run()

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
  # A step in the start of the group, not a process
  def start_known_nodes(known_nodes) do
    with :ok <- KnownNodes.start(known_nodes), do: :ignore
  end

  defp discovery do
    if Application.get_env(:secant_client, :start_node_discover, true),
      do: [{NodeDiscover, &SecantClient.NodeSupervisor.start_child_from_discovery/3}],
      else: []
  end
end
