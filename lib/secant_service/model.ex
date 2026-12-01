defmodule SecantService.Model do
  require Logger
  alias SecantService.Model
  use Phoenix.Component

  alias SecantService.NodeValues
  alias SecantService.NodeSupervisor

  # Define the struct at the top of the module
  defstruct [:active_nodes, :current_node, :values]

  @type t :: %__MODULE__{
          active_nodes: map(),
          current_node: map() | nil,
          values: map() | nil
        }

  @spec from_socket(Phoenix.LiveView.Socket.t()) :: t()
  def from_socket(socket) do
    %Model{
      active_nodes: socket.assigns.active_nodes,
      current_node: socket.assigns.current_node,
      values: socket.assigns.values
    }
  end

  @spec to_socket(Phoenix.LiveView.Socket.t(), t()) :: Phoenix.LiveView.Socket.t()
  def to_socket(socket, model) do
    socket
    |> assign(:active_nodes, model.active_nodes)
    |> assign(:current_node, model.current_node)
    |> assign(:values, model.values)
  end

  @spec get_initial_model() :: t()
  def get_initial_model() do
    active_nodes = SecantClient.NodeSupervisor.get_active_nodes()

    active_nodes = Map.new(active_nodes, fn {node_id, node} -> {node_id, node_summary(node)} end)

    %Model{
      active_nodes: active_nodes,
      current_node: nil,
      values: nil
    }
  end

  @node_summary_keys [
    :host,
    :port,
    :node_id,
    :equipment_id,
    :pubsub_topic,
    :state,
    :active,
    :uuid,
    :error,
    # how far the handshake got and where the node came from, for nodes
    # without data yet
    :idn,
    :manual
  ]

  @doc "The part of a SecantClient.NodeStatem state the node list needs."
  @spec node_summary(map()) :: map()
  def node_summary(node_state), do: Map.take(node_state, @node_summary_keys)

  @spec get_default_node_id(t()) :: {String.t(), integer()} | nil
  def get_default_node_id(model) do
    if model.active_nodes == %{} do
      nil
    else
      # Any node with running services, so the dashboard doesn't open on a
      # node that never answered; otherwise an arbitrary one
      node_ids = Map.keys(model.active_nodes)

      Enum.find(node_ids, &NodeSupervisor.services_running?/1) || List.first(node_ids)
    end
  end

  @spec set_current_node(t(), nil | {String.t(), integer()}) :: t()
  def set_current_node(model, nil) do
    model
  end

  @spec set_current_node(t(), {String.t(), integer()}) :: t()
  def set_current_node(model, node_id) do
    # Description and values come from the same NodeValues process, so they
    # always belong together even while the node services are being restarted.
    case NodeValues.get_snapshot(node_id) do
      {:ok, {db_node, values}} ->
        model
        |> Map.put(:current_node, with_check_result(db_node))
        |> Map.put(:values, values)

      {:error, _} ->
        Logger.info("Services for node #{inspect(node_id)} are not running (yet).")
        model
    end
  end

  # The SECoP check runs in the background. NodeValues takes its result from
  # the broadcast, but misses one that came before it subscribed: read it.
  defp with_check_result(%{check_result: nil} = db_node) do
    case SecantService.SecNodes.get_sec_node_check(db_node.uuid) do
      {:ok, %{check_result: result}} -> %{db_node | check_result: result}
      {:error, _reason} -> db_node
    end
  end

  defp with_check_result(db_node), do: db_node
end
