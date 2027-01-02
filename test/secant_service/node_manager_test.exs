defmodule SecantService.NodeManagerTest do
  @moduledoc """
  Node lifecycle as seen by the service: whatever secant_client reports about
  a node, the running node services must serve the description of the node's
  current uuid, and the DB must hold exactly one active record for it.
  """
  use SecantService.NodeCase, async: false
  use Oban.Testing, repo: SecantService.Repo

  require Ash.Query

  import SecantService.Generators

  alias SecantService.AcquisitionRecorder.Finaliser
  alias SecantService.FinaliserJobs
  alias SecantService.KnownNodes
  alias SecantService.SecNodes

  @desc_a %{"temp" => ["value", "status", "target"], "press" => ["value", "status"]}
  # "press" removed, "flow" added, "temp" gained a parameter
  @desc_b %{"temp" => ["value", "status", "target", "ramp"], "flow" => ["value", "status"]}

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    {:ok, node_id: unique_node_id()}
  end

  defp connect(node_id, modules) do
    state = connect_node(node_id, raw_description("eq-#{elem(node_id, 1)}", modules))
    assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
    assert uuid == state.uuid
    state
  end

  defp record_state(uuid), do: Ash.get!(SecNode, uuid).state

  defp active_records(node_id) do
    {host, port} = node_id

    SecNode
    |> Ash.Query.filter(host == ^to_string(host) and port == ^port and state == :active)
    |> Ash.read!(load: [modules: :parameters])
  end

  describe "new node" do
    test "is stored and gets services and plot cache for every parameter", %{node_id: node_id} do
      state = connect(node_id, @desc_a)

      assert NodeSupervisor.running_uuid(node_id) == state.uuid
      assert served_modules(node_id) == sorted(@desc_a)
      assert [%{uuid: uuid}] = active_records(node_id)
      assert uuid == state.uuid

      expected =
        for {module, params} <- @desc_a, param <- params, into: MapSet.new(), do: {module, param}

      assert PlotCache.parameters(node_id) == expected
    end

    test "batches live values for the plots", %{node_id: node_id} do
      %{uuid: uuid} = connect(node_id, @desc_a)
      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.plot_data(node_id))

      send_value_update(node_id, "temp", "value", [1.0, %{t: 1_700_000_001.0}])
      send_value_update(node_id, "temp", "value", [2.0, %{t: 1_700_000_002.0}])
      send_value_update(node_id, "press", "value", [3.0, %{t: 1_700_000_003.0}])
      # not in the description: dropped
      send_value_update(node_id, "nope", "value", [4.0, %{t: 1_700_000_004.0}])
      :ok = PlotCache.flush(node_id)

      assert_receive {:plot_data, {^node_id, ^uuid}, batch}

      assert Enum.sort(batch) == [
               {"press", "value", [[3.0, %{t: 1_700_000_003.0}]]},
               {"temp", "value", [[1.0, %{t: 1_700_000_001.0}], [2.0, %{t: 1_700_000_002.0}]]}
             ]
    end

    test "that is still handshaking (no description) is skipped", %{node_id: node_id} do
      state = node_state(node_id, raw_description("eq", @desc_a))
      start_supervised!({FakeNodeStatem, {node_id, %{state | description: nil}, []}})

      assert :ok = NodeManager.sync_nodes!()
      refute NodeSupervisor.services_running?(node_id)
      refute_received {:node_services_ready, ^node_id, _}
    end
  end

  describe "reconnect with a changed description" do
    # Regression: the description change used to be ignored for nodes that
    # were first seen through :new_node, leaving the services (and the UI) on
    # the old description until the app was restarted.
    test "restarts services, archives the replaced record, and updates plot caches",
         %{node_id: node_id} do
      old = connect(node_id, @desc_a)
      old_pid = NodeSupervisor.get_services_pid(node_id)

      new = change_description(node_id, raw_description("eq-b", @desc_b))
      flush_node_manager()

      assert_receive {:node_services_ready, ^node_id, new_uuid}, 5_000
      assert new_uuid == new.uuid
      assert new.uuid != old.uuid
      assert NodeSupervisor.running_uuid(node_id) == new.uuid
      assert NodeSupervisor.get_services_pid(node_id) != old_pid
      assert served_modules(node_id) == sorted(@desc_b)

      assert record_state(old.uuid) != :active
      assert [%{uuid: uuid}] = active_records(node_id)
      assert uuid == new.uuid

      parameters = PlotCache.parameters(node_id)
      assert {"flow", "value"} in parameters
      assert {"temp", "ramp"} in parameters
      refute {"press", "value"} in parameters
    end

    test "values of newly added parameters reach the services", %{node_id: node_id} do
      connect(node_id, @desc_a)
      change_description(node_id, raw_description("eq-b", @desc_b))
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      Phoenix.PubSub.subscribe(
        SecantService.PubSub,
        SecantService.Topics.processed_values(node_id)
      )

      send_value_update(node_id, "flow", "value", [12.5, %{t: 1_700_000_100.0}])

      assert_receive {:value_updates, {^node_id, ^uuid},
                      %{{"flow", "value"} => %{data_report: [12.5, _]}}}

      assert {:ok, %{data_report: [12.5, _]}} = NodeValues.get_value(node_id, "flow", "value")
    end

    test "a stale description_change message does not roll the node back", %{node_id: node_id} do
      connect(node_id, @desc_a)
      stale = change_description(node_id, raw_description("eq-b", @desc_b))
      assert_receive {:node_services_ready, ^node_id, _}, 5_000

      # The node moved on to description C before the message for B is handled
      current = node_state(node_id, raw_description("eq-c", @desc_a))
      FakeNodeStatem.put_state(node_id, current)
      broadcast("descriptive_data_change", {:description_change, topic(node_id), stale})
      flush_node_manager()

      assert NodeSupervisor.running_uuid(node_id) == current.uuid
    end

    test "pending values of the old services are written before they stop", %{node_id: node_id} do
      connect(node_id, @desc_a)
      [old_record] = active_records(node_id)

      temp_value =
        old_record.modules
        |> Enum.find(&(&1.name == "temp"))
        |> Map.fetch!(:parameters)
        |> Enum.find(&(&1.name == "value"))

      # Batched by the DB writer, not flushed yet
      send_value_update(node_id, "temp", "value", [42.5, %{t: 1_700_000_200.0}])
      :sys.get_state({:via, Registry, {Registry.NodeDBWriter, old_record.uuid}})

      change_description(node_id, raw_description("eq-b", @desc_b))
      assert_receive {:node_services_ready, ^node_id, _}, 5_000

      eventually(fn ->
        SecantService.SecNodes.Reading
        |> Ash.Query.filter(parameter_id == ^temp_value.id and value_float == 42.5)
        |> Ash.read!()
        |> Enum.any?()
      end)
    end
  end

  describe "reconnect with the same description" do
    test "keeps the services running", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      pid = NodeSupervisor.get_services_pid(node_id)

      # Plain reconnect: only the connection state changes, the uuid stays
      FakeNodeStatem.put_state(node_id, %{state | state: :initialized})
      broadcast("descriptive_data_change", {:description_change, topic(node_id), state})
      assert :ok = NodeManager.sync_nodes!()

      assert NodeSupervisor.get_services_pid(node_id) == pid
      refute_received {:node_services_ready, ^node_id, _}
    end

    test "restarts services when the state machine restarted (new uuid)", %{node_id: node_id} do
      old = connect(node_id, @desc_a)

      # A fresh uuid for the same description, e.g. after secant_client
      # restarted and lost its node table
      restarted = node_state(node_id, raw_description("eq-#{elem(node_id, 1)}", @desc_a))
      FakeNodeStatem.put_state(node_id, restarted)
      assert :ok = NodeManager.sync_nodes!()

      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == restarted.uuid
      assert record_state(old.uuid) != :active
      assert served_modules(node_id) == sorted(@desc_a)
    end
  end

  describe "node removed from the client" do
    test "stops its services and archives its record", %{node_id: node_id} do
      state = connect(node_id, @desc_a)

      remove_node(node_id)
      assert :ok = NodeManager.sync_nodes!()

      assert_receive {:node_services_stopped, ^node_id}
      refute NodeSupervisor.services_running?(node_id)
      assert record_state(state.uuid) != :active
    end

    test "comes back with fresh services when rediscovered", %{node_id: node_id} do
      connect(node_id, @desc_a)
      remove_node(node_id)
      NodeManager.sync_nodes!()
      assert_receive {:node_services_stopped, ^node_id}

      state = connect(node_id, @desc_b)

      assert NodeSupervisor.running_uuid(node_id) == state.uuid
      assert served_modules(node_id) == sorted(@desc_b)
    end
  end

  describe "close_nodes/1" do
    defp close(node_ids) do
      :ok = NodeManager.close_nodes(node_ids)
      assert_receive {:nodes_closed, result}, 5_000
      %{closed: Enum.sort(result.closed), kept: Enum.sort(result.kept)}
    end

    defp set_state_timeout(ms) do
      previous = Application.fetch_env!(:secant_service, :node_state_timeout)
      Application.put_env(:secant_service, :node_state_timeout, ms)
      on_exit(fn -> Application.put_env(:secant_service, :node_state_timeout, previous) end)
    end

    defp in_client?(node_id),
      do: Registry.whereis_name({SecantClient.Registry.NodeStatem, node_id}) != :undefined

    test "stops a disconnected node, archives its session and says it is gone",
         %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      disconnect_node(state)

      assert close([node_id]) == %{closed: [node_id], kept: []}

      assert_received {:node_services_stopped, ^node_id}
      assert_received {:node_closed, ^node_id}
      refute in_client?(node_id)
      refute NodeSupervisor.services_running?(node_id)
      assert record_state(state.uuid) != :active
    end

    test "closes a node that does not answer the handshake", %{node_id: node_id} do
      update_node(%{connect(node_id, @desc_a) | state: :could_not_initialize})
      assert close([node_id]) == %{closed: [node_id], kept: []}
    end

    # logs the expected timeout
    @tag :capture_log
    test "keeps nodes that are online, paused, connecting or do not answer",
         %{node_id: online} do
      connect(online, @desc_a)
      [paused, connecting, silent, gone] = for _ <- 1..4, do: unique_node_id()
      update_node(%{connect(paused, @desc_a) | active: false})
      update_node(%{connect(connecting, @desc_a) | state: :connected})
      disconnect_node(connect(silent, @desc_a))
      FakeNodeStatem.set_delay(silent, 1_000)
      disconnect_node(connect(gone, @desc_a))

      kept = [online, paused, connecting, silent]
      assert close([gone | kept]) == %{closed: [gone], kept: Enum.sort(kept)}

      for node_id <- kept do
        assert in_client?(node_id)
        assert NodeSupervisor.services_running?(node_id)
        refute_received {:node_closed, ^node_id}
      end
    end

    test "a node that never had services is only reported gone", %{node_id: node_id} do
      state = node_state(node_id, raw_description("eq", @desc_a))
      state = %{state | state: :disconnected, description: nil, uuid: nil}
      start_supervised!({FakeNodeStatem, {node_id, state, []}})

      assert close([node_id]) == %{closed: [node_id], kept: []}
      assert_received {:node_closed, ^node_id}
      refute_received {:node_services_stopped, ^node_id}
      assert active_records(node_id) == []
    end

    test "closing twice counts as closed both times", %{node_id: node_id} do
      disconnect_node(connect(node_id, @desc_a))
      assert close([node_id]) == %{closed: [node_id], kept: []}
      assert close([node_id]) == %{closed: [node_id], kept: []}
    end

    # logs the services going down
    @tag :capture_log
    test "archives the session when the services were down just then", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      disconnect_node(state)
      Supervisor.stop(NodeSupervisor.get_services_pid(node_id), :shutdown)

      close([node_id])

      eventually(fn -> record_state(state.uuid) != :active end)
      refute_receive {:node_services_ready, ^node_id, _}, 300
    end

    test "a full sync that finds a node gone says so", %{node_id: node_id} do
      connect(node_id, @desc_a)
      remove_node(node_id)
      NodeManager.sync_nodes!()
      assert_received {:node_closed, ^node_id}
    end

    @tag :capture_log
    test "services that crash do not", %{node_id: node_id} do
      connect(node_id, @desc_a)
      Supervisor.stop(NodeSupervisor.get_services_pid(node_id), :shutdown)

      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      refute_received {:node_closed, ^node_id}
      writer_idle(uuid)
    end

    test "a node started again meanwhile keeps its new session", %{node_id: node_id} do
      old = connect(node_id, @desc_a)
      disconnect_node(old)
      [{client, _}] = Registry.lookup(SecantClient.Registry.NodeStatem, node_id)
      ref = Process.monitor(client)

      # the task is still asking for the state when the NodeManager stops
      # listening, so the node is back before it hears that it was stopped
      # (others may be asking too, so the timeout is far above the delay)
      set_state_timeout(3_000)
      FakeNodeStatem.set_delay(node_id, 100)
      :ok = NodeManager.close_nodes([node_id])
      flush_node_manager()
      :sys.suspend(NodeManager)
      assert_receive {:DOWN, ^ref, :process, ^client, _}, 2_000
      new = connect_node(node_id, raw_description("eq-#{elem(node_id, 1)}", @desc_a))
      :sys.resume(NodeManager)

      assert_receive {:nodes_closed, %{closed: [^node_id]}}, 5_000
      flush_node_manager()
      assert NodeSupervisor.running_uuid(node_id) == new.uuid
      assert record_state(new.uuid) == :active
      assert record_state(old.uuid) != :active
      refute_received {:node_closed, ^node_id}
      writer_idle(new.uuid)
    end

    test "a node started again that sends no description still ends the old session",
         %{node_id: node_id} do
      old = connect(node_id, @desc_a)
      disconnect_node(old)
      [{client, _}] = Registry.lookup(SecantClient.Registry.NodeStatem, node_id)
      ref = Process.monitor(client)

      set_state_timeout(3_000)
      FakeNodeStatem.set_delay(node_id, 100)
      :ok = NodeManager.close_nodes([node_id])
      flush_node_manager()
      :sys.suspend(NodeManager)
      assert_receive {:DOWN, ^ref, :process, ^client, _}, 2_000
      new = node_state(node_id, raw_description("eq", @desc_a))
      new = %{new | state: :could_not_initialize, description: nil}
      start_supervised!({FakeNodeStatem, {node_id, new, []}}, id: :started_again)
      :sys.resume(NodeManager)

      assert_receive {:nodes_closed, %{closed: [^node_id]}}, 5_000
      flush_node_manager()
      assert_received {:node_services_stopped, ^node_id}
      # not taken for a crash, which would say so a second time
      refute_received {:node_services_stopped, ^node_id}
      refute_received {:node_closed, ^node_id}
      refute NodeSupervisor.services_running?(node_id)
      assert record_state(old.uuid) != :active
      assert in_client?(node_id)
    end

    test "stores the readings already received and ends the recording span",
         %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      [record] = active_records(node_id)
      temp = Enum.find(record.modules, &(&1.name == "temp"))
      value = Enum.find(temp.parameters, &(&1.name == "value"))
      eventually(fn -> SecNodes.spans_of_session!(state.uuid) != [] end)
      [%{id: span_id, ended_at: nil}] = SecNodes.spans_of_session!(state.uuid)

      send_value_update(node_id, "temp", "value", [42.5, %{t: 1_700_000_200.0}])
      writer_idle(state.uuid)
      disconnect_node(state)
      close([node_id])

      assert SecantService.SecNodes.Reading
             |> Ash.Query.filter(parameter_id == ^value.id and value_float == 42.5)
             |> Ash.exists?()

      assert [%{id: ^span_id, ended_at: %DateTime{}}] = SecNodes.spans_of_session!(state.uuid)
    end

    test "leaves the services of other nodes alone while many are closed",
         %{node_id: node_id} do
      connect(node_id, @desc_a)
      services = NodeSupervisor.get_services_pid(node_id)
      children = Supervisor.which_children(services)

      # more than are closed at a time
      stale =
        for _ <- 1..12 do
          id = unique_node_id()
          disconnect_node(connect(id, %{"temp" => ["value"]}))
          id
        end

      assert close(stale) == %{closed: Enum.sort(stale), kept: []}
      assert NodeSupervisor.get_services_pid(node_id) == services
      assert Supervisor.which_children(services) == children
    end

    # logs the expected timeout
    @tag :capture_log
    test "a node that does not answer delays neither the others nor a new node",
         %{node_id: silent} do
      disconnect_node(connect(silent, @desc_a))
      gone = unique_node_id()
      disconnect_node(connect(gone, @desc_a))
      set_state_timeout(5_000)
      FakeNodeStatem.hold(silent, :get_state)

      :ok = NodeManager.close_nodes([silent, gone])
      assert_receive {:node_closed, ^gone}, 2_000

      new = unique_node_id()
      connect_node(new, raw_description("eq", @desc_b))
      assert_receive {:node_services_ready, ^new, uuid}, 2_000
      refute_received {:nodes_closed, _}

      FakeNodeStatem.release(silent, :get_state)
      assert_receive {:nodes_closed, _}, 2_000
      writer_idle(uuid)
    end
  end

  describe "sessions" do
    # Sessions end only when their services stop. The hourly job that used to
    # end "sessions without services" asked each node's NodeValues; when one
    # was busy or restarting it archived a session that kept recording, and
    # cleanup later deleted it.

    test "an active session whose node the client does not have is archived" do
      {:ok, stale} =
        SecNodes.upsert_sec_node(%{
          uuid: Ecto.UUID.generate(),
          equipment_id: "previous_run",
          host: "localhost",
          port: 1
        })

      assert :ok = NodeManager.sync_nodes!()
      assert record_state(stale.uuid) == :processed
    end

    test "a busy node process does not end its session", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      [{node_values, _}] = Registry.lookup(Registry.NodeValues, node_id)

      :sys.suspend(node_values)

      try do
        assert :ok = NodeManager.sync_nodes!()
        AshOban.Test.schedule_and_run_triggers(SecNode)
      after
        :sys.resume(node_values)
      end

      assert record_state(state.uuid) == :active
    end

    test "a live session whose services stopped is restarted, not archived",
         %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      NodeSupervisor.stop_node_services(node_id)

      assert :ok = NodeManager.sync_nodes!()

      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == state.uuid
      assert record_state(state.uuid) == :active
      writer_idle(uuid)
    end

    for ended <- [:processed, :archived, :trashed] do
      test "a #{ended} session the node still reports is reactivated", %{node_id: node_id} do
        state = connect(node_id, @desc_a)
        NodeSupervisor.stop_node_services(node_id)
        end_session(state.uuid, unquote(ended))

        assert :ok = NodeManager.sync_nodes!()

        assert_receive {:node_services_ready, ^node_id, _}, 5_000
        assert NodeSupervisor.running_uuid(node_id) == state.uuid
        assert record_state(state.uuid) == :active
        assert [_] = active_records(node_id)
        writer_idle(state.uuid)
      end
    end

    test "a session ended while its services run is reactivated", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      end_session(state.uuid, :archived)

      assert :ok = NodeManager.sync_nodes!()

      assert record_state(state.uuid) == :active
    end

    test "archiving that finishes after a reactivation leaves the session active",
         %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      NodeSupervisor.stop_node_services(node_id)
      # as the archiving job read it
      processed = end_session(state.uuid, :processed)

      assert :ok = NodeManager.sync_nodes!()
      assert_receive {:node_services_ready, ^node_id, _}, 5_000

      assert {:error, _} = Ash.update(processed, %{}, action: :finish_archiving)
      AshOban.Test.schedule_and_run_triggers(SecNode)
      assert record_state(state.uuid) == :active
      writer_idle(state.uuid)
    end

    # logs the expected timeouts
    @tag :capture_log
    test "a new description is not lost when the node does not answer for long",
         %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      FakeNodeStatem.set_delay(node_id, 400)
      new = change_description(node_id, raw_description("eq", @desc_b))
      flush_node_manager()

      # a sync finds its services running, and has nothing to repeat
      assert :ok = NodeManager.sync_nodes!()
      assert NodeSupervisor.running_uuid(node_id) == state.uuid

      FakeNodeStatem.set_delay(node_id, 0)
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == new.uuid
      assert record_state(state.uuid) != :active
      writer_idle(uuid)
    end

    # logs the expected timeout
    @tag :capture_log
    test "the session of a node that does not answer is left alone", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      NodeSupervisor.stop_node_services(node_id)
      FakeNodeStatem.set_delay(node_id, 1_000)

      NodeManager.sync_nodes!()

      assert record_state(state.uuid) == :active
    end

    @tag :capture_log
    test "the session of a node that the client has not brought back yet is left alone" do
      {node_id, session} = connect_known()
      # it is not started again during this test
      retry_interval(60_000)
      lose_node(node_id)

      # with its services, and without
      NodeManager.sync_nodes!()
      assert NodeSupervisor.running_uuid(node_id) == session.uuid
      NodeSupervisor.stop_node_services(node_id)
      assert {:error, :incomplete} = NodeManager.sync_nodes!()
      assert record_state(session.uuid) == :active
    end

    @tag :capture_log
    test "a node the client gave up is started again and continues its session" do
      {node_id, session} = connect_known()
      services = NodeSupervisor.get_services_pid(node_id)
      lose_node(node_id)

      eventually(fn -> client_uuid(node_id) == session.uuid end)
      assert NodeSupervisor.get_services_pid(node_id) == services

      # also if its services ended meanwhile
      lose_node(node_id)
      NodeSupervisor.stop_node_services(node_id)
      eventually(fn -> client_uuid(node_id) == session.uuid end)
      eventually(fn -> NodeSupervisor.running_uuid(node_id) == session.uuid end)

      assert record_state(session.uuid) == :active
      writer_idle(session.uuid)
    end

    test "a node the client gives up again and again is started after longer pauses" do
      {node_id, _session} = connect_known()
      started = System.monotonic_time(:millisecond)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          for _ <- 1..3 do
            lose_node(node_id)
            eventually(fn -> client_uuid(node_id) != nil end)
            # seen as running, which does not shorten the next pause
            send(NodeManager, :check_missing)
            flush_node_manager()
          end

          flush_node_manager()
        end)

      pauses = Regex.scan(~r/not again within (\d+) ms/, log, capture: :all_but_first)
      assert pauses == [["200"], ["400"], ["800"]]
      # 100 ms at first, and then as announced
      assert System.monotonic_time(:millisecond) - started >= 100 + 200 + 400
    end

    @tag :capture_log
    test "a node closed after the client gave it up stays closed" do
      {node_id, session} = connect_known()
      lose_node(node_id)
      assert_stays_closed(node_id, session)
    end

    @tag :capture_log
    test "a given up node that has no services either stays closed" do
      {node_id, session} = connect_known()
      lose_node(node_id)
      NodeSupervisor.stop_node_services(node_id)
      assert_stays_closed(node_id, session)
    end

    defp assert_stays_closed(node_id, session) do
      NodeManager.close_nodes([node_id])

      assert_receive {:nodes_closed, %{closed: [^node_id]}}, 5_000
      assert record_state(session.uuid) != :active
      refute NodeSupervisor.services_running?(node_id)

      # longer than the first pause
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "state_change")
      address = SecantService.Topics.node_address(node_id)
      refute_receive {:state_change, ^address, _}, 400
      assert client_uuid(node_id) == nil
    end
  end

  # A node of an active session, started as after a restart of the service
  defp connect_known do
    session = known_session()
    node_id = {~c"127.0.0.1", session.port}
    :ok = session |> known_nodes() |> KnownNodes.start()
    on_exit(fn -> SecantClient.NodeServices.stop(node_id) end)
    eventually(fn -> NodeManager.sync_nodes!() == :ok end)
    assert NodeSupervisor.running_uuid(node_id) == session.uuid
    {node_id, session}
  end

  # Gone without being stopped, as after too many crashes of its processes
  defp lose_node(node_id) do
    [{pid, _}] = Registry.lookup(SecantClient.Registry.NodeServices, node_id)
    :ok = DynamicSupervisor.terminate_child(SecantClient.NodeSupervisor, pid)
  end

  defp client_uuid(node_id) do
    with [{pid, _}] <- Registry.lookup(SecantClient.Registry.NodeStatem, node_id),
         {:ok, state} <- SecantClient.NodeStatem.get_state(pid) do
      state.uuid
    else
      _ -> nil
    end
  catch
    :exit, _ -> nil
  end

  defp retry_interval(ms) do
    previous = Application.fetch_env!(:secant_service, :node_retry_interval)
    Application.put_env(:secant_service, :node_retry_interval, ms)
    on_exit(fn -> Application.put_env(:secant_service, :node_retry_interval, previous) end)
  end

  # nothing listens at its address
  defp known_session do
    raw = raw_description("eq", @desc_a)

    generate(
      sec_node(
        host: "127.0.0.1",
        port: SecantService.FrappyServer.free_tcp_port(),
        describe_message_raw: Jason.encode!(raw)
      )
    )
  end

  defp known_nodes(session) do
    {:ok, known} = KnownNodes.read()
    Enum.filter(known, &(&1.port == session.port))
  end

  defp end_session(uuid, state) do
    processed = uuid |> SecNodes.get_sec_node!() |> SecNodes.archive_sec_node!()

    case state do
      :processed -> processed
      :archived -> Ash.update!(processed, %{}, action: :finish_archiving)
      :trashed -> processed |> SecNodes.trash_sec_node!()
    end
  end

  # The new writer stores the initial values first; let it finish before the
  # test (and its sandbox) ends.
  defp writer_idle(uuid), do: :sys.get_state({:via, Registry, {Registry.NodeDBWriter, uuid}})

  describe "robustness" do
    # logs the expected timeout / start failure
    @tag :capture_log
    test "an unresponsive state machine neither blocks others nor loses its services",
         %{node_id: node_id} do
      slow = connect(node_id, @desc_a)
      other_id = unique_node_id()
      other = connect(other_id, @desc_b)

      # Stuck in a handshake: get_state does not answer within the timeout
      FakeNodeStatem.set_delay(node_id, 1_000)
      assert :ok = NodeManager.sync_nodes!()

      assert NodeSupervisor.running_uuid(node_id) == slow.uuid
      assert NodeSupervisor.running_uuid(other_id) == other.uuid
      refute_received {:node_services_stopped, _}
    end

    # A node the client knows from before: it is asked in the first sync, and
    # reports neither a new node nor a new description later.
    @tag :capture_log
    test "a node that answers only after the first sync is recorded without another one",
         %{node_id: node_id} do
      raw = raw_description("eq", @desc_a)
      seed_node_table(node_id, raw)
      state = node_state(node_id, raw)
      start_supervised!({FakeNodeStatem, {node_id, state, []}})
      FakeNodeStatem.hold(node_id, :get_state)

      assert {:error, :incomplete} = NodeManager.sync_nodes!()
      refute_received {:node_services_ready, ^node_id, _}

      FakeNodeStatem.release(node_id, :get_state)
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == state.uuid
      writer_idle(uuid)
    end

    test "the end of a session has its acquisition cycles looked for", %{node_id: node_id} do
      %{uuid: uuid} = connect(node_id, @desc_a)
      remove_node(node_id)
      assert :ok = NodeManager.sync_nodes!()
      assert %{state: :processed} = SecNodes.get_sec_node_state!(uuid)

      FinaliserJobs.stored()
      assert [%{args: args, queue: "acquisition_finaliser"}] = all_enqueued(worker: Finaliser)
      assert args == %{}
    end

    # logs the failed sync
    @tag :capture_log
    test "a process that is not there fails a sync, not the NodeManager", %{node_id: node_id} do
      manager = Process.whereis(NodeManager)
      supervisor = Process.whereis(NodeSupervisor)
      Process.unregister(NodeSupervisor)
      raw = raw_description("eq", @desc_a)
      state = connect_node(node_id, raw)
      flush_node_manager()
      Process.register(supervisor, NodeSupervisor)

      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == state.uuid
      assert Process.whereis(NodeManager) == manager
      writer_idle(uuid)
    end

    # logs the failed change
    @tag :capture_log
    test "a description change that is broken off is followed by a sync of all nodes",
         %{node_id: node_id} do
      old = connect(node_id, @desc_a)
      supervisor = Process.whereis(NodeSupervisor)
      Process.unregister(NodeSupervisor)
      new = change_description(node_id, raw_description("eq-b", @desc_b))
      flush_node_manager()

      # It may have stopped the old services already: trying the change again
      # then doesn't find their session, which has to be archived
      assert %{retry_delay: delay} = :sys.get_state(NodeManager)
      assert is_integer(delay)

      Process.register(supervisor, NodeSupervisor)
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == new.uuid
      assert record_state(old.uuid) != :active
      writer_idle(uuid)
    end

    # logs the expected timeout / start failure
    @tag :capture_log
    test "a failed restart is retried until the new services run", %{node_id: node_id} do
      connect(node_id, @desc_a)

      # Something still holds the name of the DB writer of the new session,
      # so starting the new services fails...
      test_pid = self()
      new_uuid = Ecto.UUID.generate()

      blocker =
        start_supervised!(
          {Task,
           fn ->
             Registry.register(Registry.NodeDBWriter, new_uuid, nil)
             send(test_pid, :registered)
             Process.sleep(:infinity)
           end}
        )

      assert_receive :registered
      new = change_description(node_id, raw_description("eq-b", @desc_b), new_uuid)
      flush_node_manager()
      refute_received {:node_services_ready, ^node_id, _}

      # ...until it is gone: a retry completes the change
      Process.exit(blocker, :kill)
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == new.uuid
      assert served_modules(node_id) == sorted(@desc_b)
    end

    # What the services' supervisor does after too many crashes of a child:
    # it exits with :shutdown, and is not restarted.
    defp give_up(node_id) do
      Supervisor.stop(NodeSupervisor.get_services_pid(node_id), :shutdown)
    end

    @tag :capture_log
    test "services that gave up are started again", %{node_id: node_id} do
      state = connect(node_id, @desc_a)

      give_up(node_id)

      assert_receive {:node_services_stopped, ^node_id}, 1_000
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == state.uuid
      assert record_state(state.uuid) == :active
      assert served_modules(node_id) == sorted(@desc_a)
    end

    @tag :capture_log
    test "services their supervisor restarted are still watched", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      old = NodeSupervisor.get_services_pid(node_id)

      Process.exit(old, :kill)
      eventually(fn -> NodeSupervisor.get_services_pid(node_id) not in [nil, old] end)
      flush_node_manager()
      give_up(node_id)

      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == state.uuid
    end

    @tag :capture_log
    test "services found by a restarted NodeManager are watched too", %{node_id: node_id} do
      state = connect(node_id, @desc_a)
      :ok = stop_supervised(NodeManager)
      start_supervised!({NodeManager, periodic_sync: false})

      give_up(node_id)

      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
      assert uuid == state.uuid
    end

    test "services of a node the client dropped are not started again", %{node_id: node_id} do
      connect(node_id, @desc_a)
      remove_node(node_id)

      give_up(node_id)
      flush_node_manager()

      refute_receive {:node_services_ready, ^node_id, _}, 300
      refute NodeSupervisor.services_running?(node_id)
    end

    test "a new node does not ask the other nodes for their state", %{node_id: node_id} do
      connect(node_id, @desc_a)
      # would log a timeout if it were asked
      FakeNodeStatem.set_delay(node_id, 1_000)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          other_id = unique_node_id()
          other = connect(other_id, @desc_b)
          assert NodeSupervisor.running_uuid(other_id) == other.uuid
        end)

      refute log =~ "could not get node state"
    end

    test "lookups on a node without services return errors instead of crashing",
         %{node_id: node_id} do
      assert NodeSupervisor.running_uuid(node_id) == nil
      assert {:error, :not_found} = NodeValues.get_snapshot(node_id)
      refute NodeSupervisor.services_running?(Ecto.UUID.generate())
    end
  end
end
