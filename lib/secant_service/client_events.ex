defmodule SecantService.ClientEvents do
  @moduledoc """
  What SecantClient broadcasts about its nodes. Only this module knows its topics
  and the name of its PubSub.

  An event is named after its message, `address` being the node's `"host:port"`:
    * `:state_change`: `{:state_change, address, state}`
    * `:description_change`: `{:description_change, address, state}`
    * `:conn_state`: `{:conn_state, address, active?}`
    * `:new_node`: `{:new_node, address, state | :connection_failed}`
    * `{:value_update, node_id}`: `{:value_update, module, parameter, report}`
    * `{:error_update, node_id}`: `{:error_update, module, accessible, report}`
  """
  alias SecantService.Topics

  @pubsub :secant_client_pubsub

  @type event ::
          :state_change
          | :description_change
          | :conn_state
          | :new_node
          | {:value_update | :error_update, Topics.node_id()}

  @doc "The name of the client's PubSub, which restarts with the node runtime."
  @spec pubsub() :: atom()
  def pubsub, do: @pubsub

  @doc """
  Subscribes the calling process to `events`, in this order. Raises when the
  PubSub is not running.
  """
  @spec subscribe([event], atom()) :: :ok
  def subscribe(events, pubsub \\ @pubsub) do
    Enum.each(events, fn event -> :ok = Phoenix.PubSub.subscribe(pubsub, topic(event)) end)
  end

  defp topic(:state_change), do: "state_change"
  defp topic(:description_change), do: "descriptive_data_change"
  defp topic(:conn_state), do: "secop_conn_state"
  defp topic(:new_node), do: "new_node"
  defp topic({:value_update, node_id}), do: "value_update:" <> Topics.node_address(node_id)
  defp topic({:error_update, node_id}), do: "error_update:" <> Topics.node_address(node_id)
end
