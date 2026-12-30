defmodule SecantServiceWeb.DistributedSystemsTest do
  @moduledoc """
  The process that assembles systems from the running nodes: which nodes it
  knows, what it remembers of those that left, when it finds a conflict, and
  that neither a slow node, the database nor a restart of the node runtime
  stops it.
  """
  use SecantService.NodeCase, async: false

  import SecantServiceWeb.SystemViewFixtures, only: [description: 3]

  alias SecantService.NodeManager
  alias SecantService.NodeValues
  alias SecantService.Topics
  alias SecantService.WatchedRecords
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

  # it starts anew, and reads every node and the records
  defp restart, do: SecantService.NodeCase.restart_distributed_systems()

  # with a database in which the functions `failing` fail
  defp restart_watched(failing \\ []) do
    WatchedRecords.watch(self(), failing)
    SecantService.NodeCase.restart_distributed_systems(WatchedRecords)
  end

  # what is remembered is in the database
  defp stored do
    eventually(fn ->
      state = :sys.get_state(DistributedSystems)
      state.db == nil and state.stored == state.known
    end)
  end

  defp heard(node_id, systems, client_state) do
    raw = description(node_id, systems, @modules)
    state = node_state(node_id, raw, NodeSupervisor.running_uuid(node_id))
    broadcast("state_change", {:state_change, topic(node_id), %{state | state: client_state}})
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
    contributed_by([ctx.a, ctx.b])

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

    # back without the system: it no longer belongs, and nobody misses it
    start(ctx.b, %{})
    eventually(fn -> magnet().missing == [] end)
    assert %{contributors: [_], left: left} = magnet()
    assert left == %{}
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
    SecantService.FakeNodeStatem.set_delay(ctx.b, 400)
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
    assert_receive :distributed_systems, 1_000
  end

  test "with its last node gone a system is still listed", ctx do
    start(ctx.a, @current)
    start(ctx.b, @voltage)
    contributed_by([ctx.a, ctx.b])
    stop(ctx.a)
    stop(ctx.b)
    magnet = contributed_by([])
    assert magnet.missing == Enum.sort([name(ctx.a), name(ctx.b)])
    assert %{entry: nil, rows: [], conflict: nil, reference: "VectorMagnet:0"} = magnet
    assert {:ok, ^magnet, nil} = DistributedSystems.fetch("magnet")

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
    contributed_by([])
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

  describe "remembering" do
    test "a node that is off is still missed after a restart of the service", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      stop(ctx.b)
      stored()
      restart()

      eventually(fn -> match?(%{missing: [_]}, magnet()) end)
      magnet = contributed_by([ctx.a])
      assert magnet.missing == [name(ctx.b)]
      assert magnet.left == %{"magnet.X.voltage" => name(ctx.b)}

      stop(ctx.a)
      restart()
      eventually(fn -> match?(%{contributors: [], missing: [_, _]}, magnet()) end)
    end

    test "a system of one node is not remembered", ctx do
      restart_watched()
      start(ctx.a, @current)
      server = Process.whereis(DistributedSystems)
      eventually(fn -> is_map_key(:sys.get_state(server).nodes, ctx.a) end)
      assert {DistributedSystems.list(), :sys.get_state(server).known} == {[], %{}}
      refute_received {:records, :remember, _}
    end

    test "a stop lets the use of the database end that is under way" do
      me = self()

      records = SecantService.HeldRecords
      SecantService.Generators.put_env(records, me)
      SecantService.NodeCase.restart_distributed_systems(records)
      assert_receive {:loading, task}
      ref = Process.monitor(task)

      stopping = Task.async(fn -> SecantService.NodeCase.restart_distributed_systems() end)
      refute_receive {:DOWN, ^ref, _, _, _}, 100
      send(task, :go)
      assert_receive {:DOWN, ^ref, _, _, :normal}
      assert {:ok, _} = Task.await(stopping)
    end

    test "both sessions of a node with a new description are recorded", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      raw = %{description(ctx.a, @current, @modules) | description: "another"}
      %{uuid: uuid} = change_description(ctx.a, raw)
      assert_receive {:node_services_ready, _, ^uuid}, 5_000
      eventually(fn -> uuid in Enum.map(magnet().contributors, & &1.uuid) end)
      stored()
      assert length(Ash.read!(SecantService.DistributedSystems.Session)) == 3
    end

    test "a node that disconnects and connects again causes no write", ctx do
      restart_watched()
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      stored()
      assert_received {:records, :remember, ["magnet", _]}

      for {state, connected?} <- [disconnected: false, initialized: true] do
        heard(ctx.b, @voltage, state)
        eventually(fn -> DistributedSystems.complete?(magnet()) == connected? end)
      end

      stored()
      refute_received {:records, :remember, _}
    end

    @tag :capture_log
    test "a node that joins while the database is off is stored later", ctx do
      restart_watched([:remember])
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      for _ <- 1..2, do: assert_receive({:records, :remember, _}, 1_000)
      assert {:ok, known, _} = SecantService.DistributedSystems.load()
      assert known == %{}

      WatchedRecords.watch(self())
      stored()
      assert {:ok, %{"magnet" => %{nodes: nodes}}, _} = SecantService.DistributedSystems.load()
      assert map_size(nodes) == 2
    end

    @tag :capture_log
    test "a service that starts without the database assembles, and learns of the rest", ctx do
      for {id, systems} <- [{ctx.a, @current}, {ctx.b, @voltage}, {ctx.c, @power}],
          do: start(id, systems)

      contributed_by([ctx.a, ctx.b, ctx.c])
      stop(ctx.c)
      stored()

      restart_watched([:load])
      assert contributed_by([ctx.a, ctx.b]).missing == []
      assert DistributedSystems.forget_node("magnet", name(ctx.c)) == {:error, :unavailable}

      WatchedRecords.watch(self())
      eventually(fn -> magnet().missing == [name(ctx.c)] end)
    end
  end

  describe "forgetting" do
    setup ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      :ok
    end

    test "is refused for what is connected or not known", ctx do
      assert DistributedSystems.forget_node("magnet", name(ctx.b)) == {:error, :connected}
      assert DistributedSystems.forget("magnet") == {:error, :connected}
      assert DistributedSystems.forget_node("magnet", "other") == {:error, :unknown}
      assert DistributedSystems.forget("other") == {:error, :unknown}
      assert contributed_by([ctx.a, ctx.b]).missing == []
    end

    test "a missing node is no longer named, until it is back", ctx do
      stop(ctx.b)
      contributed_by([ctx.a])
      assert DistributedSystems.forget_node("magnet", name(ctx.b)) == :ok
      assert %{missing: [], left: left} = magnet()
      assert left == %{}
      restart()
      eventually(fn -> match?(%{missing: []}, magnet()) end)

      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
    end

    test "a disconnected node is left out until it is connected again", ctx do
      heard(ctx.b, @voltage, :disconnected)
      eventually(fn -> not DistributedSystems.complete?(magnet()) end)
      assert DistributedSystems.forget_node("magnet", name(ctx.b)) == :ok
      assert %{contributors: [%{node_id: id}], missing: []} = magnet()
      assert id == ctx.a

      heard(ctx.b, @voltage, :initialized)
      assert DistributedSystems.complete?(contributed_by([ctx.a, ctx.b]))
    end

    test "a system with one node left is that node's own again", ctx do
      stop(ctx.b)
      contributed_by([ctx.a])
      assert DistributedSystems.forget("magnet") == :ok
      assert DistributedSystems.list() == []
      assert DistributedSystems.fetch("magnet") == :error
      assert {:ok, known, _} = SecantService.DistributedSystems.load()
      assert known == %{}
    end

    test "a system whose nodes are all disconnected is gone, though they still run", ctx do
      heard(ctx.a, @current, :disconnected)
      heard(ctx.b, @voltage, :disconnected)
      eventually(fn -> not Enum.any?(magnet().contributors, & &1.connected?) end)
      assert DistributedSystems.forget("magnet") == :ok
      assert DistributedSystems.list() == []
    end

    test "is refused while another copy of the service records", ctx do
      stop(ctx.b)
      contributed_by([ctx.a])
      set_recording_status({:waiting, :other_copy})

      for forget <- [
            fn -> DistributedSystems.forget("magnet") end,
            fn -> DistributedSystems.forget_node("magnet", name(ctx.b)) end
          ],
          do: assert(forget.() == {:error, :not_recording})

      assert magnet().missing == [name(ctx.b)]
    end

    test "what another copy changed while it recorded is read before this one goes on", ctx do
      stop(ctx.a)
      stop(ctx.b)
      stored()
      set_recording_status({:waiting, :other_copy})

      # the other copy
      {:ok, %{"magnet" => known}, _} = SecantService.DistributedSystems.load()
      node = %{address: "10.0.0.1:1", roles: ["magnet.Y"]}
      nodes = known.nodes |> Map.delete(name(ctx.b)) |> Map.put("eq-other", node)
      :ok = SecantService.DistributedSystems.remember("magnet", %{known | nodes: nodes})

      set_recording_status(:recording)
      both = Enum.sort([name(ctx.a), "eq-other"])
      eventually(fn -> magnet() && magnet().missing == both end)
      stored()
      {:ok, %{"magnet" => known}, _} = SecantService.DistributedSystems.load()
      assert known.nodes |> Map.keys() |> Enum.sort() == both
    end

    @tag :capture_log
    test "fails when it cannot be stored, and then forgets nothing", ctx do
      stop(ctx.b)
      contributed_by([ctx.a])
      stored()
      restart_watched([:forget, :forget_node])
      eventually(fn -> match?(%{missing: [_]}, magnet()) end)
      assert DistributedSystems.forget_node("magnet", name(ctx.b)) == {:error, :unavailable}
      assert DistributedSystems.forget("magnet") == {:error, :unavailable}
      assert magnet().missing == [name(ctx.b)]
    end
  end

  describe "a conflict" do
    defp node_lock({host, port} = id, name) do
      {:ok, node} = NodeValues.get_node_db(id)
      DistributedSystems.lock("#{host}:#{port}", node, name)
    end

    test "leaves a remembered system to the nodes that belong to it", ctx do
      start(ctx.a, @current)
      own = %{system: "PowerSupply:0", modules: %{current: "dev"}}
      start(ctx.b, Map.put(@voltage, :own, own))
      before = contributed_by([ctx.a, ctx.b])
      assert before.conflict == nil

      start(ctx.c, @voltage)
      eventually(fn -> magnet().conflict end)
      magnet = contributed_by([ctx.a, ctx.b])
      assert %{conflict: conflict, problems: [], entry: %{}} = magnet
      assert [reason] = conflict.reasons
      assert reason =~ "magnet.X.voltage"
      assert conflict.belongs == Enum.sort([name(ctx.a), name(ctx.b)])
      assert name(ctx.c) in Enum.map(conflict.parties, & &1.name)
      assert conflict.forget == []

      assert DistributedSystems.lock("distributed", nil, "magnet.X") == conflict
      for id <- [ctx.a, ctx.b, ctx.c], do: assert(node_lock(id, "magnet") == conflict)
      # a subsystem only the part has is locked with it, others are not
      assert node_lock(ctx.b, "axis") == conflict
      assert node_lock(ctx.b, "own") == nil
      assert DistributedSystems.lock("distributed", nil, "other") == nil

      stop(ctx.c)
      eventually(fn -> magnet() == before end)
      assert node_lock(ctx.a, "magnet") == nil
    end

    test "ends when the node that does not belong is switched off", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      start(ctx.c, @voltage)
      eventually(fn -> magnet().conflict end)

      # its services go on
      heard(ctx.c, @voltage, :disconnected)
      eventually(fn -> magnet().conflict == nil end)
      assert contributed_by([ctx.a, ctx.b]).problems == []
      assert node_lock(ctx.c, "magnet") == nil

      heard(ctx.c, @voltage, :initialized)
      eventually(fn -> magnet().conflict end)
    end

    test "of two unrelated systems ends when one is switched off", ctx do
      start(ctx.a, @voltage)
      start(ctx.b, @voltage)
      eventually(fn -> magnet() end)
      heard(ctx.b, @voltage, :disconnected)
      # what is left is a system of node A alone
      eventually(fn -> magnet() == nil end)
    end

    test "of a system nobody remembers leaves no view", ctx do
      start(ctx.a, @voltage)
      start(ctx.b, @voltage)
      eventually(fn -> magnet() end)
      assert %{problems: [_], entry: nil, known?: false} = magnet()
      assert %{belongs: [], forget: []} = magnet().conflict
      assert node_lock(ctx.a, "magnet")
    end

    test "is what a node causes that provides a role of a missing one", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      stop(ctx.b)
      stored()
      restart()
      start(ctx.c, @voltage)

      eventually(fn -> match?(%{conflict: %{}}, magnet()) end)
      magnet = contributed_by([ctx.a])
      assert magnet.conflict.forget == [name(ctx.b)]
      assert [reason] = magnet.conflict.reasons
      assert reason =~ name(ctx.b) and reason =~ name(ctx.c)

      # it was replaced
      assert DistributedSystems.forget_node("magnet", name(ctx.b)) == :ok
      assert %{conflict: nil, missing: []} = contributed_by([ctx.a, ctx.c])
    end

    test "is also what a node with a blank equipment id causes", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      start(ctx.c, @voltage)
      eventually(fn -> magnet().conflict end)

      # such a node cannot be stored, so it is only made blank here
      c = ctx.c

      :sys.replace_state(DistributedSystems, fn %{nodes: %{^c => {node, connected?}}} = state ->
        put_in(state.nodes[c], {%{node | equipment_id: ""}, connected?})
      end)

      heard(ctx.b, @voltage, :disconnected)
      eventually(fn -> match?(%{conflict: %{forget: [_]}}, magnet()) end)
      assert magnet().conflict.forget == [name(ctx.b)]
      contributed_by([ctx.a, ctx.b])
      assert Enum.any?(magnet().conflict.reasons, &(&1 =~ Topics.node_address(c)))
    end

    test "is what a node causes that provides a role of a disconnected one", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      heard(ctx.b, @voltage, :disconnected)
      start(ctx.c, @voltage)
      eventually(fn -> magnet().conflict end)
      assert magnet().conflict.forget == [name(ctx.b)]
      contributed_by([ctx.a, ctx.b])

      assert DistributedSystems.forget_node("magnet", name(ctx.b)) == :ok
      assert contributed_by([ctx.a, ctx.c]).conflict == nil

      # nor does it matter that a node outside is disconnected
      heard(ctx.b, @voltage, :disconnected)

      # the old one is back: now it is the one that does not belong
      heard(ctx.b, @voltage, :initialized)
      eventually(fn -> magnet().conflict end)
      assert contributed_by([ctx.a, ctx.c]).conflict.forget == []
    end

    test "between the nodes that belong to a system leaves no view", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      stop(ctx.b)
      start(ctx.b, put_in(@voltage.magnet.system, "VectorMagnet:1"))
      eventually(fn -> magnet().conflict end)
      assert %{problems: [reason], entry: nil, known?: true, missing: []} = magnet()
      assert reason =~ "VectorMagnet:1"

      stop(ctx.b)
      start(ctx.b, @voltage)
      assert %{conflict: nil, problems: []} = contributed_by([ctx.a, ctx.b])
    end

    test "is not what another spelling of the name is", ctx do
      start(ctx.a, @current)
      start(ctx.b, @voltage)
      contributed_by([ctx.a, ctx.b])
      start(ctx.c, %{Magnet: @power.magnet, axis: @power.axis})
      eventually(fn -> magnet().notices != [] end)
      assert %{conflict: nil, problems: [], entry: %{}} = contributed_by([ctx.a, ctx.b])
    end
  end
end
