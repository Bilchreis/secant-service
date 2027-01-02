defmodule SecantService.ClientNodeTest do
  use ExUnit.Case, async: true

  import SecantService.NodeFixtures, only: [unique_node_id: 0]

  alias SecantService.ClientNode
  alias SecantService.FakeNodeStatem

  setup do
    node_id = unique_node_id()
    state = %{node_id: node_id, state: :initialized, active: true, uuid: "a", description: %{}}
    pid = start_supervised!({FakeNodeStatem, {node_id, state, []}})
    %{node_id: node_id, state: state, pid: pid}
  end

  test "a state machine that answers", %{node_id: node_id, state: state, pid: pid} do
    assert ClientNode.get_state(pid, 1_000) == {:ok, state}

    assert ClientNode.snapshot(node_id) ==
             {:ok, pid, %{state: :initialized, active: true, uuid: "a"}}
  end

  test "one that is busy is not taken for one that is gone", %{node_id: node_id, pid: pid} do
    FakeNodeStatem.hold(node_id, :get_state)
    assert {:error, {:timeout, _}} = ClientNode.get_state(pid, 10)
    assert ClientNode.snapshot(node_id, 10) == :error

    stop_supervised!({FakeNodeStatem, node_id})
    assert ClientNode.get_state(pid, 1_000) == :gone
    assert ClientNode.snapshot(node_id) == :error
  end
end
