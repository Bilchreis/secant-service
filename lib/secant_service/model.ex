defmodule SecantService.Model do
  @moduledoc """
  The dashboard's state in the LiveView socket: the nodes, the selected one and its values.
  """

  require Logger
  alias SecantService.Model
  use Phoenix.Component

  alias SecantService.NodeGroups
  alias SecantService.NodeSupervisor
  alias SecantService.NodeValues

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
  def get_initial_model do
    %Model{
      active_nodes: node_states(),
      current_node: nil,
      values: nil
    }
  end

  @doc """
  The nodes the client has, by node id, with the last state each has published. Waits for none of
  them.
  """
  @spec node_states() :: %{{charlist(), integer()} => map()}
  def node_states do
    Map.new(SecantClient.NodeSupervisor.get_active_nodes(), fn {node_id, state} ->
      {node_id, node_summary(state)}
    end)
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
    # nil if the connection was not lost
    :disconnected_at,
    # for nodes without data yet: how far the handshake got, and where the node came from
    :idn,
    :manual,
    # nil if the node did not answer to a failed handshake
    :handshake_error
  ]

  @spec node_summary(map()) :: map()
  def node_summary(node_state), do: Map.take(node_state, @node_summary_keys)

  @doc """
  The node the dashboard opens on: an online one with running services, else the one with services
  that disconnected last, else any.
  """
  @spec get_default_node_id(t()) :: {String.t(), integer()} | nil
  def get_default_node_id(model) do
    nodes = model.active_nodes |> NodeGroups.from_nodes() |> NodeGroups.sort_members()
    node = Enum.find(nodes, List.first(nodes), &NodeSupervisor.services_running?(&1.node_id))
    node && node.node_id
  end

  @spec set_current_node(t(), nil | {String.t(), integer()}) :: t()
  def set_current_node(model, nil) do
    model
  end

  @spec set_current_node(t(), {String.t(), integer()}) :: t()
  def set_current_node(model, node_id) do
    case NodeValues.get_snapshot(node_id) do
      {:ok, {db_node, values}} ->
        model
        |> Map.put(:current_node, with_background_results(db_node))
        |> Map.put(:values, values)

      {:error, _} ->
        Logger.debug("Services for node #{inspect(node_id)} are not running (yet).")
        model
    end
  end

  # NodeValues misses a result that came before it subscribed
  defp with_background_results(%{check_result: check, schemata: schemata} = db_node)
       when is_nil(check) or is_nil(schemata) do
    case SecantService.SecNodes.get_sec_node_background_results(db_node.uuid) do
      {:ok, stored} ->
        %{
          db_node
          | check_result: check || stored.check_result,
            schemata: schemata || stored.schemata
        }

      {:error, _reason} ->
        db_node
    end
  end

  defp with_background_results(db_node), do: db_node
end
