defmodule SecantService.KnownNodes do
  @moduledoc """
  The nodes of the active sessions, which are connected again when recording
  starts, each with its session.

  With the session `secant_client` knows a node's uuid and description before
  it is connected. The node keeps the uuid if it reports the same description,
  so its session continues; with another one it gets a new uuid, and
  `SecantService.NodeManager` archives the session. Until it is connected it
  looks like a node that was disconnected.
  """
  require Logger

  alias SecantClient.NodeSupervisor
  alias SecantService.SecNodes

  # as for the nodes that discovery finds
  @reconnect_backoff 5_000

  @doc """
  The start options for `SecantClient.NodeSupervisor.start_child/1`, one per
  address. Of several active sessions with the same address the newest is
  continued. A session without a stored description can't be: its node is
  connected and gets a new one.
  """
  @spec read() :: {:ok, [map()]} | {:error, term()}
  def read do
    query = [
      select: [:uuid, :host, :port, :inserted_at, :describe_message_raw],
      sort: [inserted_at: :desc]
    ]

    with {:ok, sessions} <- SecNodes.active_sec_nodes(query: query) do
      {:ok, sessions |> Enum.uniq_by(&{&1.host, &1.port}) |> Enum.map(&start_options/1)}
    end
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, reason}
  end

  defp start_options(session) do
    options = address_options({String.to_charlist(session.host), session.port})

    case session.describe_message_raw do
      nil ->
        options

      description ->
        Map.put(options, :session, %{uuid: session.uuid, raw_description: description})
    end
  end

  defp address_options({host, port}),
    do: %{host: host, port: port, reconnect_backoff: @reconnect_backoff}

  @doc """
  The nodes the client was not told to stop, but does not run: it is about to
  bring them back, or gave them up because their processes crashed too often.
  """
  @spec missing() :: [SecantService.Topics.node_id()]
  def missing do
    Enum.reject(NodeSupervisor.remembered(), &running?/1)
  rescue
    # the client's registry is restarting
    ArgumentError -> []
  end

  # `whereis_name/1` also checks that the process is alive
  defp running?(node_id),
    do: Registry.whereis_name({SecantClient.Registry.NodeServices, node_id}) != :undefined

  @doc """
  Starts a missing node again. The client continues the session it remembers
  for it. One that runs by now, or was closed, is left as it is.
  """
  @spec start_again(SecantService.Topics.node_id()) :: :ok | {:error, term()}
  def start_again(node_id) do
    if node_id in missing(), do: start_node(address_options(node_id)), else: :ok
  catch
    # the client's supervisor is restarting
    :exit, reason -> {:error, reason}
  end

  @doc """
  Starts the nodes, without waiting for their connections. One that is running
  is left as it is. Stops at the first that can't be started.
  """
  @spec start([map()]) :: :ok | {:error, term()}
  def start(nodes) do
    if nodes != [], do: Logger.info("Connecting to the #{length(nodes)} nodes of active sessions")

    Enum.reduce_while(nodes, :ok, fn node, :ok ->
      case start_node(node) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp start_node(node) do
    case NodeSupervisor.start_child(node) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      other -> {:error, {:node_not_started, {node.host, node.port}, other}}
    end
  end
end
