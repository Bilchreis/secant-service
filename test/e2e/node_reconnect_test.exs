defmodule SecantService.E2E.NodeReconnectTest do
  @moduledoc """
  End to end: a real SEC node (the frappy demo cryostat) goes away and comes
  back, and the service and dashboard have to follow.
  """
  use SecantServiceWeb.ConnCase, node: true, async: false

  alias SecantService.FrappyServer
  alias SecantService.SecNodes
  alias SecantService.SecNodes.SecNode

  require Ash.Query

  @moduletag :frappy
  @moduletag :tmp_dir
  @moduletag timeout: 180_000

  @host ~c"127.0.0.1"
  # The socket retries a lost connection every 100 ms
  @reconnect_timeout 60_000

  setup %{tmp_dir: tmp_dir} do
    tcp_port = FrappyServer.free_tcp_port()
    node_id = {@host, tcp_port}

    frappy = FrappyServer.start(tmp_dir, tcp_port, equipment_id: "cryo_before")
    # Tracks the running frappy across restarts; not linked, so it is still
    # there when on_exit runs after the test process died
    {:ok, agent} = Agent.start(fn -> frappy end)

    on_exit(fn -> stop_client(node_id) end)

    on_exit(fn ->
      FrappyServer.stop(Agent.get(agent, & &1))
      Agent.stop(agent)
    end)

    {:ok, _pid} =
      SecantClient.NodeSupervisor.start_child(%{
        host: @host,
        port: tcp_port,
        manual: true,
        reconnect_backoff: 100
      })

    uuid = wait_for_running_uuid(node_id, fn uuid -> uuid != nil end)

    %{node_id: node_id, tcp_port: tcp_port, uuid: uuid, frappy: frappy, agent: agent}
  end

  test "a node that returns with a changed description is served as a new node", ctx do
    assert %SecNode{state: :active, equipment_id: "cryo_before"} = Ash.get!(SecNode, ctx.uuid)

    {:ok, view, _html} = live(ctx.conn, "/dashboard?node=127.0.0.1:#{ctx.tcp_port}")
    assert has_element?(view, "#uuid-#{ctx.uuid}")

    # The client holds values of the old session, which the new one must not get.
    # Its recording starts before the node sends new ones in their place.
    wait_for_values(ctx.node_id)

    restarted_at =
      restart_frappy(ctx,
        equipment_id: "cryo_after",
        description: "a changed description",
        values_after: 1
      )

    new_uuid =
      wait_for_running_uuid(ctx.node_id, fn uuid -> uuid not in [nil, ctx.uuid] end)

    assert %SecNode{state: :active, equipment_id: "cryo_after"} = Ash.get!(SecNode, new_uuid)
    refute Ash.get!(SecNode, ctx.uuid).state == :active

    wait_for_values(ctx.node_id)

    # the open dashboard switches over to the new node
    FrappyServer.wait_until(10_000, "the dashboard to show the new node", fn ->
      has_element?(view, "#uuid-#{new_uuid}")
    end)

    refute has_element?(view, "#uuid-#{ctx.uuid}")

    # Values of the old session would have their old times: the node gives all its
    # values new ones when it starts
    [{writer, _}] = Registry.lookup(Registry.NodeDBWriter, new_uuid)

    stored =
      FrappyServer.wait_until(10_000, "stored readings of the new node", fn ->
        send(writer, :flush_parameter_batch)
        readings = readings(new_uuid)
        Enum.any?(readings, &match?({"cryo:target", _}, &1)) && readings
      end)

    assert [] = Enum.filter(stored, fn {_, time} -> DateTime.before?(time, restarted_at) end)
  end

  test "a node that reconnects with the same description stays the same node", ctx do
    services_pid = NodeSupervisor.get_services_pid(ctx.node_id)

    FrappyServer.stop(ctx.frappy)
    wait_for_client_state(ctx.node_id, :disconnected)

    # a sync during the outage must leave the node alone
    NodeManager.sync_nodes!()

    assert NodeSupervisor.get_services_pid(ctx.node_id) == services_pid
    assert Ash.get!(SecNode, ctx.uuid).state == :active

    frappy = FrappyServer.start(ctx.tmp_dir, ctx.tcp_port, equipment_id: "cryo_before")
    Agent.update(ctx.agent, fn _ -> frappy end)

    wait_for_client_state(ctx.node_id, :initialized)
    NodeManager.sync_nodes!()

    assert client_state(ctx.node_id).uuid == ctx.uuid
    assert NodeSupervisor.get_services_pid(ctx.node_id) == services_pid
    assert Ash.get!(SecNode, ctx.uuid).state == :active
  end

  test "closing a node that went away stops the attempts, and it returns as a new session",
       ctx do
    node_id = ctx.node_id
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())

    FrappyServer.stop(ctx.frappy)
    wait_for_client_state(node_id, :disconnected)
    lost_at = client_state(node_id).disconnected_at
    assert DateTime.diff(DateTime.utc_now(), lost_at) in 0..60

    NodeManager.close_nodes([node_id])
    assert_receive {:nodes_closed, %{closed: [^node_id], kept: []}}, 10_000
    assert_received {:node_closed, ^node_id}
    refute NodeSupervisor.services_running?(node_id)
    refute Ash.get!(SecNode, ctx.uuid).state == :active

    # nothing connects to the address any more, though it answers again: the
    # client tried every 100 ms before
    {:ok, listener} = :gen_tcp.listen(ctx.tcp_port, ip: {127, 0, 0, 1}, reuseaddr: true)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 1_000)
    :gen_tcp.close(listener)

    frappy = FrappyServer.start(ctx.tmp_dir, ctx.tcp_port, equipment_id: "cryo_before")
    Agent.update(ctx.agent, fn _ -> frappy end)

    {:ok, _pid} =
      SecantClient.NodeSupervisor.start_child(%{
        host: @host,
        port: ctx.tcp_port,
        manual: true,
        reconnect_backoff: 100
      })

    uuid = wait_for_running_uuid(node_id, fn uuid -> uuid not in [nil, ctx.uuid] end)
    assert Ash.get!(SecNode, uuid).state == :active
    refute Ash.get!(SecNode, ctx.uuid).state == :active
  end

  test "a discovered node that never answers is not stored and does not block the dashboard",
       ctx do
    dead_port = FrappyServer.free_tcp_port()
    dead_id = {@host, dead_port}

    # like discovery: not manual, so the client keeps retrying
    {:ok, _pid} =
      SecantClient.NodeSupervisor.start_child(%{
        host: @host,
        port: dead_port,
        reconnect_backoff: 100
      })

    on_exit(fn -> stop_client(dead_id) end)
    wait_for_client_state(dead_id, :disconnected)

    NodeManager.sync_nodes!()

    refute NodeSupervisor.services_running?(dead_id)
    assert [] = SecNode |> Ash.Query.filter(port == ^dead_port) |> Ash.read!()

    # the dashboard opens on the node that has data
    {:ok, view, _html} = live(ctx.conn, "/dashboard")
    assert has_element?(view, "#uuid-#{ctx.uuid}")

    # the dead node's tab shows a notice and keeps the other tabs reachable
    {:ok, view, _html} = live(ctx.conn, "/dashboard?node=127.0.0.1:#{dead_port}")
    assert has_element?(view, "#node-unavailable")
    assert has_element?(view, ~s(#handshake-step-discover[data-status="done"]))
    assert has_element?(view, ~s(#handshake-step-connect[data-status="failed"]))
    assert has_element?(view, ~s(#handshake-step-identify[data-status="pending"]))
    assert has_element?(view, ~s([id="node-tab-127.0.0.1:#{ctx.tcp_port}"]))

    view
    |> element(~s([id="node-tab-127.0.0.1:#{ctx.tcp_port}"]))
    |> render_click()

    path = assert_patch(view)
    assert URI.decode(path) == "/dashboard?node=127.0.0.1:#{ctx.tcp_port}"
    refute has_element?(view, "#node-unavailable")
    assert has_element?(view, "#uuid-#{ctx.uuid}")
  end

  # returns a time at which the old server had stopped and the new one not started
  defp restart_frappy(ctx, opts) do
    FrappyServer.stop(ctx.frappy)
    restarted_at = DateTime.utc_now()
    frappy = FrappyServer.start(ctx.tmp_dir, ctx.tcp_port, opts)
    Agent.update(ctx.agent, fn _ -> frappy end)
    restarted_at
  end

  defp wait_for_values(node_id) do
    FrappyServer.wait_until(10_000, "values of the node", fn ->
      match?({:ok, %{"cryo" => %{"value" => _, "target" => _}}}, NodeValues.get_values(node_id))
    end)
  end

  defp readings(uuid) do
    for parameter <- SecNodes.parameters_of_node!(uuid),
        reading <- SecNodes.readings!(parameter.id),
        do: {"#{parameter.module.name}:#{parameter.name}", reading.timestamp}
  end

  defp wait_for_running_uuid(node_id, accept?) do
    FrappyServer.wait_until(@reconnect_timeout, "node services of #{inspect(node_id)}", fn ->
      with true <- NodeSupervisor.services_running?(node_id),
           {:ok, node_db} <- NodeValues.get_node_db(node_id),
           true <- accept?.(node_db.uuid) do
        node_db.uuid
      else
        _ -> nil
      end
    end)
  end

  defp wait_for_client_state(node_id, expected) do
    FrappyServer.wait_until(@reconnect_timeout, "client state #{expected}", fn ->
      client_state(node_id).state == expected
    end)
  end

  defp client_state(node_id) do
    [{pid, _}] = Registry.lookup(SecantClient.Registry.NodeStatem, node_id)
    {:ok, state} = SecantClient.NodeStatem.get_state(pid)
    state
  end

  # so that the client does not remember it either
  defp stop_client(node_id), do: SecantClient.NodeServices.stop(node_id)
end
