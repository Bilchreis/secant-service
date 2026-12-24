defmodule SecantService.ModelTest do
  @moduledoc "The dashboard's node list: what it keeps of a node, and which node it opens on."
  use SecantService.NodeCase, async: false

  alias SecantService.Model

  @modules %{"temp" => ["value"]}
  @noon ~U[2026-01-01 12:00:00Z]

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    :ok
  end

  # with services, unless the node never got that far
  defp connect do
    node_id = unique_node_id()
    state = connect_node(node_id, raw_description("eq", @modules))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    state
  end

  defp never_connected do
    node_id = unique_node_id()
    state = node_state(node_id, raw_description("eq", @modules))
    state = %{state | state: :disconnected, description: nil, uuid: nil}
    start_supervised!({FakeNodeStatem, {node_id, state, []}})
    state
  end

  # only the nodes of this test, whatever else runs
  defp default(states) do
    model = Model.get_initial_model()
    nodes = Map.take(model.active_nodes, Enum.map(states, & &1.node_id))
    Model.get_default_node_id(%{model | active_nodes: nodes})
  end

  test "keeps when a node disconnected" do
    state = disconnect_node(connect(), @noon)
    assert %{disconnected_at: @noon} = Model.get_initial_model().active_nodes[state.node_id]
  end

  test "asks the nodes together, however many are slow to answer" do
    slow =
      for _ <- 1..min(System.schedulers_online() * 5, 100) do
        state = never_connected()
        FakeNodeStatem.set_delay(state.node_id, 300)
        state.node_id
      end

    {time, model} = :timer.tc(&Model.get_initial_model/0, :millisecond)

    assert Enum.all?(slow, &is_map_key(model.active_nodes, &1))
    # in turns of one per scheduler this takes 1500 ms
    assert time < 1_200
  end

  test "opens on the online node among stale ones" do
    stale =
      for minute <- 1..3, do: disconnect_node(connect(), DateTime.add(@noon, minute, :minute))

    online = connect()
    more = disconnect_node(connect(), @noon)

    assert default([online, more | stale]) == online.node_id
  end

  test "opens on the last to disconnect when none is online" do
    first = disconnect_node(connect(), @noon)
    last = disconnect_node(connect(), DateTime.add(@noon, 1, :minute))

    assert default([first, last, never_connected()]) == last.node_id
  end

  test "opens on any node when none has data, and on nothing without nodes" do
    node = never_connected()
    assert default([node]) == node.node_id
    assert default([]) == nil
  end
end
