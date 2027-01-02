defmodule SecantServiceWeb.SystemNavCacheTest do
  use ExUnit.Case, async: true

  alias SecantService.Topics
  alias SecantServiceWeb.SystemNav.Cache

  defp entry(address, name, connected? \\ true) do
    %{
      key: "#{address}/#{name}",
      address: address,
      equipment_id: "eq_#{name}",
      local_name: name,
      target: name,
      online?: connected?,
      disconnected_at: nil,
      state: if(connected?, do: :initialized, else: :disconnected),
      module_count: 1,
      members: [%{key: "#{address}/#{name}", local_name: name, depth: 0, view?: true}]
    }
  end

  defp start_cache(opts) do
    id = System.unique_integer([:positive])
    name = :"sys_nav_cache_#{id}"
    table = :"sys_nav_table_#{id}"
    pubsub = Keyword.get(opts, :pubsub, :"sys_nav_pubsub_#{id}")

    unless Keyword.has_key?(opts, :pubsub) do
      start_supervised!({Phoenix.PubSub, name: pubsub})
    end

    Phoenix.PubSub.subscribe(pubsub, Topics.system_nav())

    list_running = Keyword.get(opts, :list_running, fn -> [] end)

    default_running_uuid = fn id_to_find ->
      Enum.find_value(list_running.(), fn {nid, uuid} -> if nid == id_to_find, do: uuid end)
    end

    full_opts =
      Keyword.merge(
        [
          name: name,
          table: table,
          pubsub: pubsub,
          subscribe?: false,
          list_running: list_running,
          running_uuid: default_running_uuid
        ],
        opts
      )

    pid = start_supervised!({Cache, full_opts})
    # Ensure handle_continue(:warm) has run
    _ = :sys.get_state(pid)
    assert_receive :system_nav_reset, 1_000
    %{pid: pid, name: name, table: table, pubsub: pubsub}
  end

  defp wait_for_waiters(server, node_id, count, attempts \\ 100) do
    case :sys.get_state(server).in_flight do
      %{^node_id => %{waiters: waiters}} when length(waiters) == count ->
        :ok

      _ when attempts > 0 ->
        Process.sleep(5)
        wait_for_waiters(server, node_id, count, attempts - 1)

      other ->
        flunk("expected #{count} waiters for #{inspect(node_id)}, got: #{inspect(other)}")
    end
  end

  test "warms on startup and serves snapshot and get_node synchronously from ETS with exclude" do
    a = {~c"127.0.0.1", 10_001}
    b = {~c"127.0.0.1", 10_002}
    entries_a = [entry("127.0.0.1:10001", "sys_a")]
    entries_b = [entry("127.0.0.1:10002", "sys_b")]

    list_running = fn -> [{a, "uuid-a"}, {b, "uuid-b"}] end

    reader = fn
      ^a -> {:ok, {"uuid-a", entries_a}}
      ^b -> {:ok, {"uuid-b", entries_b}}
    end

    %{table: table} = start_cache(list_running: list_running, reader: reader)

    assert_receive {:system_nav_updated, ^a, _, {"uuid-a", ^entries_a}}, 1_000
    assert_receive {:system_nav_updated, ^b, _, {"uuid-b", ^entries_b}}, 1_000

    assert Cache.snapshot(table: table, exclude: a, list_running: list_running) ==
             {%{b => {"uuid-b", entries_b}}, []}

    assert {%{^a => {"uuid-a", ^entries_a}, ^b => {"uuid-b", ^entries_b}}, []} =
             Cache.snapshot(table: table, list_running: list_running)

    assert {:ok, {"uuid-a", ^entries_a}} =
             Cache.get_node(a, table: table, running_uuid: fn ^a -> "uuid-a" end)

    assert :not_running = Cache.get_node(a, table: table, running_uuid: fn ^a -> nil end)
  end

  test "snapshot filters out non-running nodes and reports missing or mismatched uuids" do
    a = {~c"127.0.0.1", 10_011}
    b = {~c"127.0.0.1", 10_012}
    entries_a = [entry("127.0.0.1:10011", "sys_a")]

    %{table: table} =
      start_cache(
        list_running: fn -> [{a, "uuid-a1"}] end,
        reader: fn ^a -> {:ok, {"uuid-a1", entries_a}} end
      )

    assert_receive {:system_nav_updated, ^a, _, {"uuid-a1", ^entries_a}}, 1_000

    # a restarted with a new uuid, b is running but uncached
    assert {cached, missing} =
             Cache.snapshot(
               table: table,
               list_running: fn -> [{a, "uuid-a2"}, {b, "uuid-b1"}] end
             )

    assert cached == %{}
    assert Enum.sort(missing) == Enum.sort([a, b])

    # a stopped without a stop event: never returned from snapshot
    assert Cache.snapshot(table: table, list_running: fn -> [] end) == {%{}, []}
  end

  test "coalesces concurrent fetch_node calls into one read" do
    a = {~c"127.0.0.1", 10_021}
    entries_a = [entry("127.0.0.1:10021", "sys_a")]
    parent = self()
    counter = :counters.new(1, [])

    reader = fn ^a ->
      :counters.add(counter, 1, 1)
      send(parent, {:reader_started, self()})

      receive do
        :release -> {:ok, {"uuid-a", entries_a}}
      end
    end

    %{name: name, table: table} =
      start_cache(
        running_uuid: fn ^a -> "uuid-a" end,
        reader: reader
      )

    t1 = Task.async(fn -> Cache.fetch_node(a, name) end)
    assert_receive {:reader_started, reader_pid}, 1_000
    t2 = Task.async(fn -> Cache.fetch_node(a, name) end)
    wait_for_waiters(name, a, 2)

    send(reader_pid, :release)

    assert {:ok, {"uuid-a", ^entries_a}} = Task.await(t1)
    assert {:ok, {"uuid-a", ^entries_a}} = Task.await(t2)
    assert :counters.get(counter, 1) == 1

    # Subsequent fetch hits ETS without invoking the reader again
    assert {:ok, {"uuid-a", ^entries_a}} = Cache.fetch_node(a, name)
    assert :counters.get(counter, 1) == 1

    assert {%{^a => {"uuid-a", ^entries_a}}, []} =
             Cache.snapshot(table: table, list_running: fn -> [{a, "uuid-a"}] end)
  end

  test "discards stale refresh completion when session uuid changes mid-flight" do
    a = {~c"127.0.0.1", 10_025}
    entries_v1 = [entry("127.0.0.1:10025", "v1")]
    entries_v2 = [entry("127.0.0.1:10025", "v2")]
    parent = self()
    uuid_agent = start_supervised!({Agent, fn -> "uuid-1" end})

    reader = fn ^a ->
      send(parent, {:reader_started, self()})

      receive do
        {:reply, result} -> result
      end
    end

    %{name: name, table: table} =
      start_cache(
        running_uuid: fn ^a -> Agent.get(uuid_agent, & &1) end,
        reader: reader
      )

    t1 = Task.async(fn -> Cache.fetch_node(a, name) end)
    assert_receive {:reader_started, pid1}, 1_000

    # Session replaced before pid1 completes
    Agent.update(uuid_agent, fn _ -> "uuid-2" end)

    # A stale result from uuid-1 is discarded, never written to ETS or broadcast
    send(pid1, {:reply, {:ok, {"uuid-1", entries_v1}}})
    assert :error = Task.await(t1, 1_000)
    assert :ets.lookup(table, a) == []
    refute_received {:system_nav_updated, ^a, _, _}

    # A new fetch reads uuid-2 and caches it
    t2 = Task.async(fn -> Cache.fetch_node(a, name) end)
    assert_receive {:reader_started, pid2}, 1_000
    send(pid2, {:reply, {:ok, {"uuid-2", entries_v2}}})

    assert {:ok, {"uuid-2", ^entries_v2}} = Task.await(t2, 1_000)
    assert_receive {:system_nav_updated, ^a, _, {"uuid-2", ^entries_v2}}, 1_000
  end

  test "fetch_node replaces an in-flight job when running uuid changed, carrying waiters" do
    a = {~c"127.0.0.1", 10_026}
    entries_v2 = [entry("127.0.0.1:10026", "v2")]
    parent = self()
    uuid_agent = start_supervised!({Agent, fn -> "uuid-1" end})

    reader = fn ^a ->
      send(parent, {:reader_started, self()})

      receive do
        {:reply, result} -> result
      end
    end

    %{name: name} =
      start_cache(
        running_uuid: fn ^a -> Agent.get(uuid_agent, & &1) end,
        reader: reader
      )

    t1 = Task.async(fn -> Cache.fetch_node(a, name) end)
    assert_receive {:reader_started, pid1}, 1_000
    ref1 = Process.monitor(pid1)

    # Node restarted with uuid-2 before a second fetch arrives
    Agent.update(uuid_agent, fn _ -> "uuid-2" end)
    t2 = Task.async(fn -> Cache.fetch_node(a, name) end)

    assert_receive {:DOWN, ^ref1, :process, ^pid1, _}, 1_000
    assert_receive {:reader_started, pid2}, 1_000
    wait_for_waiters(name, a, 2)

    send(pid2, {:reply, {:ok, {"uuid-2", entries_v2}}})
    assert {:ok, {"uuid-2", ^entries_v2}} = Task.await(t1, 1_000)
    assert {:ok, {"uuid-2", ^entries_v2}} = Task.await(t2, 1_000)
  end

  test "slow node times out cleanly without blocking other nodes or triggering duplicate direct reads" do
    slow = {~c"127.0.0.1", 10_031}
    fast = {~c"127.0.0.1", 10_032}
    entries_fast = [entry("127.0.0.1:10032", "fast")]
    slow_calls = :counters.new(1, [])

    reader = fn
      ^slow ->
        :counters.add(slow_calls, 1, 1)

        receive do
          :never -> :ok
        end

      ^fast ->
        {:ok, {"uuid-fast", entries_fast}}
    end

    %{name: name, table: table} =
      start_cache(
        read_timeout_ms: 80,
        running_uuid: fn
          ^slow -> "uuid-slow"
          ^fast -> "uuid-fast"
        end,
        reader: reader
      )

    # Call deadline shorter than task timeout returns :error without a duplicate direct read
    assert :error = Cache.fetch_node(slow, name, 25)
    assert {:ok, {"uuid-fast", ^entries_fast}} = Cache.fetch_node(fast, name)
    assert :counters.get(slow_calls, 1) == 1

    assert {%{^fast => {"uuid-fast", ^entries_fast}}, [^slow]} =
             Cache.snapshot(
               table: table,
               list_running: fn -> [{slow, "uuid-slow"}, {fast, "uuid-fast"}] end
             )
  end

  test "handles node_services_ready, state_change (including while in flight), and node_services_stopped" do
    a = {~c"127.0.0.1", 10_041}
    topic_a = Topics.node_address(a)
    entries_live = [entry(topic_a, "sys_a", true)]
    entries_off = [entry(topic_a, "sys_a", false)]
    parent = self()

    reader = fn ^a ->
      send(parent, {:reading, self()})

      receive do
        :go -> {:ok, {"uuid-a", entries_live}}
      end
    end

    %{pid: pid, table: table} =
      start_cache(running_uuid: fn ^a -> "uuid-a" end, reader: reader)

    # Trigger node_services_ready, then deliver a disconnect while the read is in flight
    send(pid, {:node_services_ready, a, "uuid-a"})
    assert_receive {:reading, reader_pid}, 1_000

    send(pid, {:state_change, topic_a, %{state: :disconnected, uuid: "uuid-a"}})
    _ = :sys.get_state(pid)

    send(reader_pid, :go)
    assert_receive {:system_nav_updated, ^a, _, {"uuid-a", ^entries_off}}, 1_000

    # Reconnect updates ETS in place and broadcasts once
    send(pid, {:state_change, topic_a, %{state: :initialized, uuid: "uuid-a"}})
    assert_receive {:system_nav_updated, ^a, _, {"uuid-a", ^entries_live}}, 1_000

    # Duplicate state_change with same connected? emits no broadcast
    send(pid, {:state_change, topic_a, %{state: :initialized, uuid: "uuid-a"}})
    _ = :sys.get_state(pid)
    refute_received {:system_nav_updated, ^a, _, _}

    # All a client process that was started again says before its handshake ends
    send(pid, {:new_node, topic_a, %{state: :connected, uuid: "uuid-a"}})
    assert_receive {:system_nav_updated, ^a, _, {"uuid-a", [%{online?: false}]}}, 1_000

    # node_services_stopped deletes from ETS and broadcasts removal
    send(pid, {:node_services_stopped, a})
    assert_receive {:system_nav_removed, ^a}, 1_000
    assert Cache.snapshot(table: table, list_running: fn -> [{a, "uuid-a"}] end) == {%{}, [a]}
  end

  test "keeps when a node disconnected, and forgets it once the node is back" do
    a = {~c"127.0.0.1", 10_045}
    topic_a = Topics.node_address(a)
    at = ~U[2026-01-01 14:32:00Z]

    %{pid: pid} =
      start_cache(
        list_running: fn -> [{a, "uuid-a"}] end,
        reader: fn ^a -> {:ok, {"uuid-a", [entry(topic_a, "sys_a")]}} end
      )

    assert_receive {:system_nav_updated, ^a, _, _}, 1_000

    lost = %{state: :disconnected, uuid: "uuid-a", disconnected_at: at}
    send(pid, {:state_change, topic_a, lost})
    assert_receive {:system_nav_updated, ^a, _, {"uuid-a", [entry]}}, 1_000
    assert %{online?: false, disconnected_at: ^at} = entry

    send(pid, {:state_change, topic_a, %{lost | state: :initialized, disconnected_at: nil}})
    assert_receive {:system_nav_updated, ^a, _, {"uuid-a", [entry]}}, 1_000
    assert %{online?: true, disconnected_at: nil} = entry
  end

  test "system_definitions prunes stopped nodes, broadcasts removals, and refreshes running nodes" do
    a = {~c"127.0.0.1", 10_051}
    b = {~c"127.0.0.1", 10_052}
    entries_a1 = [entry("127.0.0.1:10051", "a_v1")]
    entries_a2 = [entry("127.0.0.1:10051", "a_v2")]
    entries_b = [entry("127.0.0.1:10052", "b")]

    agent =
      start_supervised!({Agent, fn -> %{running: [{a, "ua"}, {b, "ub"}], a: entries_a1} end})

    %{pid: pid, table: table} =
      start_cache(
        list_running: fn -> Agent.get(agent, & &1.running) end,
        reader: fn
          ^a -> {:ok, {"ua", Agent.get(agent, & &1.a)}}
          ^b -> {:ok, {"ub", entries_b}}
        end
      )

    assert_receive {:system_nav_updated, ^a, _, {"ua", ^entries_a1}}, 1_000
    assert_receive {:system_nav_updated, ^b, _, {"ub", ^entries_b}}, 1_000

    # b stopped without a stop event, and a now produces v2 entries
    Agent.update(agent, fn _ -> %{running: [{a, "ua"}], a: entries_a2} end)
    send(pid, {:system_definitions, 1})

    assert_receive {:system_nav_removed, ^b}, 1_000
    assert_receive {:system_nav_updated, ^a, _, {"ua", ^entries_a2}}, 1_000
    assert :ets.lookup(table, b) == []

    assert {%{^a => {"ua", ^entries_a2}}, []} =
             Cache.snapshot(table: table, list_running: fn -> [{a, "ua"}] end)
  end

  test "survives client_pubsub restart and re-subscribes automatically" do
    id = System.unique_integer([:positive])
    pubsub = :"sys_nav_pubsub_restart_#{id}"
    client_pubsub = :"sys_nav_client_pubsub_#{id}"
    a = {~c"127.0.0.1", 10_061}
    topic_a = Topics.node_address(a)
    entries_live = [entry(topic_a, "sys_a", true)]
    entries_off = [entry(topic_a, "sys_a", false)]

    start_supervised!({Phoenix.PubSub, name: pubsub}, id: :main_pubsub)
    {:ok, client_pid} = Phoenix.PubSub.Supervisor.start_link(name: client_pubsub)

    %{pid: cache_pid} =
      start_cache(
        pubsub: pubsub,
        client_pubsub: client_pubsub,
        subscribe?: true,
        client_pubsub_retry_ms: 20,
        list_running: fn -> [{a, "ua"}] end,
        reader: fn ^a -> {:ok, {"ua", entries_live}} end
      )

    assert_receive {:system_nav_updated, ^a, _, {"ua", ^entries_live}}, 1_000

    # Crash client_pubsub abnormally; the cache must stay alive
    registry_pid = Process.whereis(client_pubsub)
    adapter_pid = Process.whereis(Module.concat(client_pubsub, Adapter_supervisor))

    refs =
      Enum.map(
        Enum.filter([client_pid, registry_pid, adapter_pid], &is_pid/1),
        &Process.monitor/1
      )

    Process.unlink(client_pid)
    Process.exit(client_pid, :kill)

    for ref <- refs do
      assert_receive {:DOWN, ^ref, :process, _pid, _reason}, 1_000
    end

    # Restart client_pubsub under the same name
    start_supervised!({Phoenix.PubSub, name: client_pubsub}, id: :client_pubsub_restarted)

    # Wait for the cache to re-subscribe and refresh
    assert_receive {:system_nav_updated, ^a, _, {"ua", ^entries_live}}, 1_000
    assert Process.alive?(cache_pid)

    # New state_change broadcasts on the restarted client_pubsub are received
    Phoenix.PubSub.broadcast(
      client_pubsub,
      "state_change",
      {:state_change, topic_a, %{state: :disconnected, uuid: "ua"}}
    )

    assert_receive {:system_nav_updated, ^a, _, {"ua", ^entries_off}}, 1_000
  end

  test "a node that could not be read is read again while its services run" do
    a = {~c"127.0.0.1", 10_081}
    entries = [entry(Topics.node_address(a), "sys_a")]
    reads = start_supervised!({Agent, fn -> 0 end})

    start_cache(
      list_running: fn -> [{a, "ua"}] end,
      read_timeout_ms: 50,
      read_retry_ms: 20,
      reader: fn ^a ->
        case Agent.get_and_update(reads, &{&1, &1 + 1}) do
          0 -> :error
          1 -> Process.sleep(:infinity)
          _ -> {:ok, {"ua", entries}}
        end
      end
    )

    assert_receive {:system_nav_updated, ^a, _, {"ua", ^entries}}, 1_000
  end

  test "handles task supervisor outage without crashing the cache" do
    a = {~c"127.0.0.1", 10_071}

    %{pid: cache_pid, name: name} =
      start_cache(
        task_supervisor: :nonexistent_system_nav_task_sup,
        running_uuid: fn ^a -> "ua" end,
        reader: fn ^a -> {:ok, {"ua", []}} end
      )

    assert :error = Cache.fetch_node(a, name)
    assert Process.alive?(cache_pid)
  end
end
