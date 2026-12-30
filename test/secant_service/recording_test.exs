defmodule SecantService.RecordingTest do
  @moduledoc """
  The recording group as it runs in production: with the nodes of the active
  sessions and a NodeManager that syncs at once. The nodes are real ones of the
  client, at addresses where nothing listens.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import SecantService.Generators

  import SecantService.NodeFixtures,
    only: [eventually: 1, raw_description: 2, send_value_update: 4, set_recording_status: 1]

  alias Ecto.Adapters.SQL.Sandbox
  alias SecantClient.NodeDiscover
  alias SecantService.FrappyServer
  alias SecantService.KnownNodes
  alias SecantService.NodeManager
  alias SecantService.NodeSupervisor
  alias SecantService.Recording
  alias SecantService.RecordingControl
  alias SecantService.RecordingLock
  alias SecantService.Repo
  alias SecantService.SecNodes

  @moduletag :capture_log
  @host ~c"127.0.0.1"

  # With `database: :away` only the test process reaches the database, until it
  # shares its connection.
  setup tags do
    owner = Sandbox.start_owner!(Repo, shared: tags[:database] != :away)
    on_exit(fn -> Sandbox.stop_owner(owner) end)

    # after the test the group is what the other tests expect
    on_exit(fn ->
      if Process.whereis(Recording), do: idle()
      Application.put_env(:secant_service, :start_node_manager, false)
      restart_runtime()
      recording()
    end)

    Application.put_env(:secant_service, :start_node_manager, true)
    {:ok, owner: owner, app: Process.whereis(SecantService.Supervisor)}
  end

  # the service starts, as far as connecting and recording is concerned
  defp restart_runtime do
    :ok = Supervisor.terminate_child(SecantService.Supervisor, SecantService.NodeRuntime)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, SecantService.NodeRuntime)
  end

  # The group is up, and nothing it started is still busy with the database: a
  # process that is stopped during a query would end the connection that all
  # share here.
  defp recording do
    group = eventually(fn -> Process.whereis(NodeSupervisor) && Process.whereis(Recording) end)

    if Recording.automatic?() do
      eventually(fn -> Process.whereis(NodeManager) end)
      :sys.get_state(NodeManager)
      idle()
    end

    group
  end

  defp idle do
    for {_node_id, services} <- NodeSupervisor.list_services(),
        {_id, pid, :worker, _} <- Supervisor.which_children(services),
        is_pid(pid),
        do: :sys.get_state(pid)
  end

  # another group than `old`, after it has ended
  defp next_group(old) do
    eventually(fn -> Process.whereis(Recording) not in [nil, old] end)
    recording()
  end

  defp session(opts \\ []) do
    raw = raw_description("eq", %{"temp" => ["value", "status"]})

    [host: "127.0.0.1", port: FrappyServer.free_tcp_port()]
    |> Keyword.merge(describe_message_raw: Jason.encode!(raw), equipment_id: "eq")
    |> Keyword.merge(opts)
    |> sec_node()
    |> generate()
  end

  defp node_id(session), do: {@host, session.port}
  defp state(session), do: Ash.get!(SecNodes.SecNode, session.uuid).state
  defp continued?(session), do: NodeSupervisor.running_uuid(node_id(session)) == session.uuid

  defp client_pid(session) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, node_id(session)) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  describe "KnownNodes.read/0" do
    test "gives an active session as start options" do
      %{port: port, uuid: uuid, describe_message_raw: raw} = session()

      assert {:ok, [known]} = KnownNodes.read()

      assert %{host: @host, port: ^port, session: %{uuid: ^uuid, raw_description: ^raw}} = known
      refute known[:manual]
    end

    test "of two sessions with the same address gives the newest" do
      old = session(inserted_at: ~U[2026-01-01 00:00:00Z])
      new = session(port: old.port, inserted_at: ~U[2026-01-02 00:00:00Z])

      assert {:ok, [%{session: %{uuid: uuid}}]} = KnownNodes.read()
      assert uuid == new.uuid
    end

    test "gives a node without a stored description without a session" do
      %{port: port} = session(describe_message_raw: nil)

      assert {:ok, [%{port: ^port} = known]} = KnownNodes.read()
      refute is_map_key(known, :session)
    end

    test "leaves out sessions that have ended" do
      session() |> SecNodes.archive_sec_node!()
      session() |> SecNodes.archive_sec_node!() |> SecNodes.trash_sec_node!()

      assert KnownNodes.read() == {:ok, []}
    end

    test "says when the sessions can't be read" do
      Sandbox.mode(Repo, :manual)
      assert {:error, _} = KnownNodes.read()
    end
  end

  describe "a start of the service" do
    test "continues every active session, also of nodes that are off", %{app: app} do
      sessions = for _ <- 1..3, do: session()
      restart_runtime()
      recording()

      for session <- sessions do
        eventually(fn -> continued?(session) end)
        assert state(session) == :active
      end

      idle()

      # nothing changes with the next syncs either
      eventually(fn -> NodeManager.sync_nodes!() == :ok end)
      assert Enum.all?(sessions, &(continued?(&1) and state(&1) == :active))
      assert Process.whereis(SecantService.Supervisor) == app
    end

    test "a second time before a node was reached continues them as well" do
      session = session()

      for _ <- 1..2 do
        restart_runtime()
        recording()
        eventually(fn -> continued?(session) end)
        idle()
      end

      assert state(session) == :active
    end

    test "archives the older of two sessions of one address, and one without a description" do
      old = session(inserted_at: ~U[2026-01-01 00:00:00Z])
      new = session(port: old.port, inserted_at: ~U[2026-01-02 00:00:00Z])
      unknown = session(describe_message_raw: nil)
      restart_runtime()
      recording()

      eventually(fn -> continued?(new) and state(old) != :active end)
      eventually(fn -> state(unknown) != :active end)
      assert state(new) == :active
      # it is connected all the same
      assert client_pid(unknown)
    end

    test "does not connect to a closed node" do
      session = session()
      SecNodes.archive_sec_node!(session)
      restart_runtime()
      recording()

      assert client_pid(session) == nil
      assert state(session) != :active
    end

    @tag database: :away
    test "waits until the sessions can be read", %{owner: owner, app: app} do
      session = session()

      log =
        capture_log(fn ->
          restart_runtime()
          control = Process.whereis(RecordingControl)
          # several comparisons
          for _ <- 1..3, do: send(control, :compare)
          assert %{status: :failing} = :sys.get_state(control)
          assert Process.whereis(Recording) == nil
          assert client_pid(session) == nil
        end)

      # said once
      assert [_, _] = String.split(log, "Recording could not be started")

      Sandbox.mode(Repo, {:shared, owner})
      eventually(fn -> continued?(session) end)
      assert state(session) == :active
      assert Process.whereis(SecantService.Supervisor) == app
    end
  end

  describe "the group" do
    setup do
      session = session()
      restart_runtime()
      group = recording()
      eventually(fn -> continued?(session) end)
      idle()
      {:ok, session: session, group: group, control: Process.whereis(RecordingControl)}
    end

    test "comes back after it gave up, and leaves the connections alone", ctx do
      client = client_pid(ctx.session)
      services = NodeSupervisor.get_services_pid(node_id(ctx.session))

      # the way a supervisor ends when its children crash too often
      Supervisor.stop(Recording, :shutdown)

      next_group(ctx.group)
      eventually(fn -> continued?(ctx.session) end)
      assert NodeSupervisor.get_services_pid(node_id(ctx.session)) != services
      assert client_pid(ctx.session) == client
      assert state(ctx.session) == :active
      assert Process.whereis(RecordingControl) == ctx.control
      assert Process.whereis(SecantService.Supervisor) == ctx.app
    end

    test "starts a new run each time, in a table that outlives it", ctx do
      table = :secant_service_recording_run
      :ets.insert(table, {"a span"})

      Supervisor.stop(Recording, :shutdown)
      next_group(ctx.group)

      assert :ets.info(table, :owner) == Process.whereis(SecantService.NodeRuntime)
      refute :ets.member(table, "a span")
    end

    test "outlives a crash of RecordingControl", ctx do
      ref = Process.monitor(ctx.control)
      Process.exit(ctx.control, :kill)
      assert_receive {:DOWN, ^ref, :process, _, :killed}

      control = eventually(fn -> Process.whereis(RecordingControl) end)
      assert %{status: :running} = :sys.get_state(control)
      assert Process.whereis(Recording) == ctx.group
      assert continued?(ctx.session)
      assert Process.whereis(SecantService.Supervisor) == ctx.app
    end

    test "does not start while a known node can't be started", ctx do
      # something else has the name of the node's state machine
      late = session()
      {:ok, _} = Registry.register(SecantClient.Registry.NodeStatem, node_id(late), nil)

      Supervisor.stop(Recording, :shutdown)
      eventually(fn -> :sys.get_state(ctx.control).status == :failing end)
      assert Process.whereis(NodeManager) == nil
      assert state(late) == :active
      assert state(ctx.session) == :active

      Registry.unregister(SecantClient.Registry.NodeStatem, node_id(late))
      eventually(fn -> continued?(late) and continued?(ctx.session) end)
      assert state(late) == :active
    end
  end

  describe "beside another copy of the service" do
    # how often the active sessions are read
    defp count_reads do
      test = self()
      id = make_ref()

      :telemetry.attach(
        id,
        [:secant_service, :repo, :query],
        fn _event, _measured, %{query: query}, _config ->
          if query =~ "describe_message_raw", do: send(test, :sessions_read)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)
    end

    test "a copy that waits starts no node, reads and ends no session, and then takes over" do
      session = session()
      count_reads()
      set_recording_status({:waiting, :other_copy})
      restart_runtime()

      control = Process.whereis(RecordingControl)
      for _ <- 1..3, do: send(control, :compare)
      assert %{status: :waiting} = :sys.get_state(control)
      refute_received :sessions_read
      assert Process.whereis(Recording) == nil
      assert SecantClient.NodeSupervisor.remembered() == []

      # connected by a page that did not know it yet
      {:ok, _} = SecantClient.NodeSupervisor.start_child(%{host: @host, port: session.port})
      eventually(fn -> SecantClient.NodeSupervisor.remembered() == [] end)
      eventually(fn -> client_pid(session) == nil end)
      assert state(session) == :active

      RecordingLock.store(:recording, false)
      recording()
      eventually(fn -> continued?(session) end)
      assert_received :sessions_read
      assert state(session) == :active
    end

    test "a copy that has to stop stores what it has and leaves the sessions active" do
      session = session()
      module = generate(sec_module(sec_node_id: session.uuid, name: "temp"))
      parameter = generate(parameter(module_id: module.id, name: "value"))

      restart_runtime()
      recording()
      eventually(fn -> continued?(session) end)
      idle()

      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
      now = System.os_time(:second)
      for i <- 1..5, do: send_value_update(node_id(session), "temp", "value", [i, %{t: now + i}])
      set_recording_status({:waiting, :other_copy})

      node_id = node_id(session)
      assert_receive {:node_services_stopped, ^node_id}, 5_000
      assert_receive {:node_closed, ^node_id}, 5_000
      eventually(fn -> :sys.get_state(RecordingControl).status == :waiting end)

      values = parameter.id |> SecNodes.readings!() |> Enum.map(& &1.value_float)
      assert Enum.sort(values) == [1.0, 2.0, 3.0, 4.0, 5.0]
      assert Process.whereis(Recording) == nil
      assert SecantClient.NodeSupervisor.remembered() == []
      assert client_pid(session) == nil
      assert state(session) == :active
    end

    test "a crash of the lock does not interrupt recording" do
      Application.put_env(:secant_service, :recording_lock, true)

      on_exit(fn ->
        Application.put_env(:secant_service, :recording_lock, false)
        RecordingLock.forget()
      end)

      session = session()
      restart_runtime()
      assert Process.whereis(Recording) == nil

      start_supervised!({RecordingLock, key: System.unique_integer([:positive]), interval: 50})
      group = recording()
      eventually(fn -> continued?(session) end)
      idle()

      lock = Process.whereis(RecordingLock)
      Process.exit(lock, :kill)
      eventually(fn -> Process.whereis(RecordingLock) not in [nil, lock] end)
      :sys.get_state(RecordingLock)
      :sys.get_state(RecordingControl)
      assert Process.whereis(Recording) == group
      assert continued?(session)
    end
  end

  describe "discovery" do
    # Only what would be started: a scan would reach real nodes
    defp child_ids do
      {:ok, {_flags, children}} = Recording.init([])
      Enum.map(children, & &1.id)
    end

    test "is not started with the client's setting off" do
      refute NodeDiscover in child_ids()

      restart_runtime()
      recording()
      assert Process.whereis(NodeDiscover) == nil
    end

    test "starts last, after the known nodes and the NodeManager" do
      Application.put_env(:secant_client, :start_node_discover, true)
      ids = child_ids()
      Application.put_env(:secant_client, :start_node_discover, false)

      assert ids == [:known_nodes, NodeSupervisor, NodeManager, NodeDiscover]
    end
  end
end
