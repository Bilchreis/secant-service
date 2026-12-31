defmodule SecantService.Model do
  @moduledoc """
  The node list state of the dashboard: the active nodes, the selected one and
  its values, kept in and restored from the LiveView socket.
  """

  require Logger
  alias SecantService.Model
  use Phoenix.Component

  alias SecantService.NodeGroups
  alias SecantService.NodeSupervisor
  alias SecantService.NodeValues
  alias SecantService.Topics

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

  @initial_state_timeout Application.compile_env(:secant_service, :client_state_timeout, 500)
  # Only waiting: nodes stuck in a handshake time out together, not in turns
  @state_concurrency 100

  @spec get_initial_model() :: t()
  def get_initial_model do
    {active_nodes, _silent} = node_states()

    %Model{
      active_nodes: active_nodes,
      current_node: nil,
      values: nil
    }
  end

  @doc """
  What a node list shows of a node that did not answer yet: it is there, but
  nothing says that it is fine.
  """
  @spec silent_node({charlist(), integer()}) :: map()
  def silent_node({host, port} = node_id) do
    %{
      host: host,
      port: port,
      node_id: node_id,
      equipment_id: nil,
      pubsub_topic: Topics.node_address(node_id),
      state: :connecting,
      active: true,
      uuid: nil,
      disconnected_at: nil
    }
  end

  @doc """
  The nodes the client has, by node id, and the ids of those that did not
  answer in time, e.g. in a handshake.
  """
  @spec node_states() :: {%{node_id => map()}, [node_id]} when node_id: {charlist(), integer()}
  def node_states do
    {answered, silent} =
      Registry.select(SecantClient.Registry.NodeStatem, [
        {{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}
      ])
      |> Task.async_stream(
        fn {id, pid} ->
          try do
            case :gen_statem.call(pid, :get_state, @initial_state_timeout) do
              {:ok, _state} = ok -> ok
              _ -> :error
            end
          catch
            :exit, {:timeout, _call} -> {:silent, id}
            # gone meanwhile
            :exit, _ -> :error
          end
        end,
        max_concurrency: @state_concurrency,
        timeout: @initial_state_timeout + 200,
        on_timeout: :kill_task,
        zip_input_on_exit: true,
        ordered: false
      )
      |> Enum.reduce({%{}, []}, fn
        {:ok, {:ok, %{node_id: node_id} = state}}, {answered, silent} ->
          {Map.put(answered, node_id, node_summary(state)), silent}

        {:ok, {:silent, id}}, {answered, silent} ->
          {answered, [id | silent]}

        {:exit, {{id, _pid}, :timeout}}, {answered, silent} ->
          {answered, [id | silent]}

        _, acc ->
          acc
      end)

    {answered, silent}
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
    # when the connection was lost, nil if it was not
    :disconnected_at,
    # how far the handshake got and where the node came from, for nodes
    # without data yet
    :idn,
    :manual,
    # what the node answered to a failed handshake, nil if nothing
    :handshake_error
  ]

  @doc "The part of a SecantClient.NodeStatem state the node list needs."
  @spec node_summary(map()) :: map()
  def node_summary(node_state), do: Map.take(node_state, @node_summary_keys)

  @doc """
  The node the dashboard opens on: an online one with running services, else
  the one with services that disconnected last, so it doesn't open on a node
  that never answered; else any.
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
    # Description and values come from the same NodeValues process, so they
    # always belong together even while the node services are being restarted.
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

  # The SECoP check and the schemata run in the background. NodeValues takes
  # their results from the broadcasts, but misses one that came before it
  # subscribed: read them.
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
