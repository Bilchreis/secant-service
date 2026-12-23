defmodule SecantServiceWeb.DistributedSystemsTest do
  @moduledoc """
  The process that assembles systems from the running nodes: which nodes it
  knows, what it remembers of those that left, and that neither a slow node
  nor a restart of the node runtime stops it.
  """
  use SecantService.NodeCase, async: false

  import SecantServiceWeb.SystemViewFixtures, only: [description: 3]

  alias SecantService.NodeManager
  alias SecantService.NodeValues
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet}

  @current %{
    magnet: %{system: "VectorMagnet:0", modules: %{X: "axis"}},
    axis: %{system: "PowerSupply:0", modules: %{current: "dev"}}
  }
  @voltage put_in(@current.axis.modules, %{voltage: "dev"})
  @power put_in(@current.axis.modules, %{power: "dev"})
  @modules %{"dev" => ~w(value status target)}

  setup do
    previous = Application.fetch_env(:secant_service, :systems)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Application.put_env(:secant_service, :systems, [PowerSupply, VectorMagnet])
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    {:ok, a: unique_node_id(), b: unique_node_id(), c: unique_node_id()}
  end

  # it starts anew and reads every node
  defp restart do
    :ok = Supervisor.terminate_child(SecantService.Supervisor, DistributedSystems)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, DistributedSystems)
  end

  defp start(node_id, systems) do
    connect_node(node_id, description(node_id, systems, @modules))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  defp stop(node_id) do
    remove_node(node_id)
    assert :ok = NodeManager.sync_nodes!()
    assert_receive {:node_services_stopped, ^node_id}, 5_000
  end

  defp magnet, do: Enum.find(DistributedSystems.list(), &(&1.root == "magnet"))
  defp name({_host, port}), do: "eq-sv-#{port}"

  # the names of the contributing nodes, once they are `nodes`
  defp contributed_by(nodes) do
    names = nodes |> Enum.map(&name/1) |> Enum.sort()

    eventually(fn ->
      with %{} = magnet <- magnet(),
           ^names <- magnet.contributors |> Enum.map(& &1.equipment_id) |> Enum.sort(),
           do: magnet,
           else: (_ -> nil)
    end)
  end

  test "a slow node holds up no other, and is added once it answers", ctx do
    for {id, systems} <- [{ctx.a, @current}, {ctx.b, @voltage}, {ctx.c, @power}],
        do: start(id, systems)

    contributed_by([ctx.a, ctx.b, ctx.c])

    [{slow, _}] = Registry.lookup(Registry.NodeValues, ctx.c)
    :sys.suspend(slow)
    restart()
    magnet = contributed_by([ctx.a, ctx.b])
    assert magnet.missing == []

    :sys.resume(slow)
    contributed_by([ctx.a, ctx.b, ctx.c])
  end

  test "what a node that left provided is remembered until it is back", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    # nobody ever provided `power`: nothing is said about it
    assert contributed_by([ctx.a, ctx.b]).left == %{}

    stop(ctx.b)
    magnet = contributed_by([ctx.a])
    assert magnet.missing == [name(ctx.b)]
    assert magnet.left == %{"magnet.X.voltage" => name(ctx.b)}
    refute DistributedSystems.complete?(magnet)

    # back in the system, but without that role
    start(ctx.b, @power)
    magnet = contributed_by([ctx.a, ctx.b])
    assert {magnet.missing, magnet.left} == {[], %{}}

    stop(ctx.b)
    assert contributed_by([ctx.a]).left == %{"magnet.X.power" => name(ctx.b)}

    # back without the system: it is one of node A alone
    start(ctx.b, %{})
    eventually(fn -> magnet() == nil end)
  end

  test "a role that moved to another node is not gone", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])
    stop(ctx.b)
    start(ctx.c, @voltage)
    magnet = contributed_by([ctx.a, ctx.c])
    assert {magnet.missing, magnet.left} == {[name(ctx.b)], %{}}
  end

  test "a connected node takes the place of a disconnected one with its equipment id", ctx do
    [first, second] = Enum.sort_by([ctx.a, ctx.c], &topic/1)
    same_id = &%{description(&1, @current, @modules) | equipment_id: "shared"}

    for id <- [first, second] do
      connect_node(id, same_id.(id))
      assert_receive {:node_services_ready, ^id, _}, 5_000
    end

    start(ctx.b, @voltage)

    contributes = fn node_id ->
      eventually(fn ->
        with %{contributors: [_, _] = nodes} = magnet <- magnet(),
             true <- node_id in Enum.map(nodes, & &1.node_id),
             do: DistributedSystems.complete?(magnet) and magnet.missing == []
      end)
    end

    contributes.(first)

    for {state, node_id} <- [disconnected: second, initialized: first] do
      uuid = NodeSupervisor.running_uuid(first)
      state = %{node_state(first, same_id.(first), uuid) | state: state}
      broadcast("state_change", {:state_change, topic(first), state})
      contributes.(node_id)
    end
  end

  test "a new description of a connected node leaves it connected", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])

    # heard while it is not being read, about the session that ends then
    raw = description(ctx.a, @current, @modules)
    state = node_state(ctx.a, raw, NodeSupervisor.running_uuid(ctx.a))
    broadcast("state_change", {:state_change, topic(ctx.a), state})

    %{uuid: uuid} = change_description(ctx.a, %{raw | description: "another"})
    assert_receive {:node_services_ready, _, ^uuid}, 5_000

    eventually(fn ->
      magnet = magnet()

      uuid in Enum.map(magnet.contributors, & &1.uuid) and
        DistributedSystems.complete?(magnet)
    end)
  end

  test "a client that was busy when asked for its state is asked again", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])

    # longer than it waits
    SecantService.FakeNodeStatem.set_delay(ctx.b, 700)
    restart()
    listed = contributed_by([ctx.a, ctx.b])
    assert Enum.map(listed.contributors, & &1.connected?) |> Enum.sort() == [false, true]

    # no change of state is sent
    SecantService.FakeNodeStatem.set_delay(ctx.b, 0)
    eventually(fn -> Enum.all?(magnet().contributors, & &1.connected?) end, 5_000)
  end

  test "of two reads of one node only the later counts", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])
    [{busy, _}] = Registry.lookup(Registry.NodeValues, ctx.a)
    :sys.suspend(busy)

    server = Process.whereis(DistributedSystems)
    for _ <- 1..2, do: send(server, {:read, ctx.a})
    assert server |> :sys.get_state() |> Map.fetch!(:reads) |> map_size() == 1

    # heard during the later read
    raw = description(ctx.a, @current, @modules)
    state = node_state(ctx.a, raw, NodeSupervisor.running_uuid(ctx.a))
    broadcast("state_change", {:state_change, topic(ctx.a), %{state | state: :disconnected}})
    :sys.resume(busy)

    eventually(fn -> :sys.get_state(server).reads == %{} end)
    refute DistributedSystems.complete?(magnet())
  end

  test "pages are told when it starts anew", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])
    stop(ctx.b)
    contributed_by([ctx.a])

    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.distributed_systems())
    restart()
    # what is left is a system of node A alone: the list stays empty
    assert_receive :distributed_systems, 1_000
  end

  test "with its last node gone a system is not listed, but still known", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])
    stop(ctx.a)
    stop(ctx.b)
    eventually(fn -> DistributedSystems.list() == [] end)
    assert DistributedSystems.fetch("magnet") == :error

    start(ctx.b, @voltage)
    assert contributed_by([ctx.b]).missing == [name(ctx.a)]
  end

  @tag :capture_log
  test "it goes on after the client's PubSub was gone", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])
    server = Process.whereis(DistributedSystems)

    # stopped with everything that hangs on it, the way the node runtime
    # restarts; the services of both nodes go with it
    :ok = stop_supervised(NodeManager)
    :ok = Supervisor.terminate_child(SecantService.Supervisor, SecantService.NodeRuntime)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, SecantService.NodeRuntime)
    start_supervised!({NodeManager, periodic_sync: false})
    eventually(fn -> DistributedSystems.list() == [] end)
    assert Process.whereis(DistributedSystems) == server

    for id <- [ctx.a, ctx.b], do: stop_supervised({SecantService.FakeNodeStatem, id})
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])

    # subscribed again: it hears of a node disconnecting
    eventually(fn -> :sys.get_state(server).pubsub_ref != nil end)
    state = %{node_state(ctx.a, description(ctx.a, @current, @modules)) | state: :disconnected}
    broadcast("state_change", {:state_change, topic(ctx.a), state})

    eventually(fn ->
      Enum.any?(magnet().contributors, &(&1.equipment_id == name(ctx.a) and not &1.connected?))
    end)

    assert {:ok, _} = NodeValues.get_node_db(ctx.b)
  end
end
