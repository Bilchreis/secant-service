defmodule SecantService.NodeValuesTest do
  @moduledoc """
  Error reports from the node must be kept next to the value they belong to,
  and nothing a node sends may take the node services down.
  """
  use SecantService.NodeCase, async: false

  import ExUnit.CaptureLog

  @desc %{"temp" => ["value", "status", "target"]}

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.processed_values(node_id))
    connect_node(node_id, raw_description("eq-#{elem(node_id, 1)}", @desc))
    assert_receive {:node_services_ready, ^node_id, uuid}, 5_000
    # the values known at the start, for pages that are open already
    assert_receive {:value_updates, {^node_id, ^uuid},
                    %{{"temp", "value"} => %{data_report: [1.0, _]}}}

    {:ok, node_id: node_id, values_pid: values_pid(node_id)}
  end

  defp values_pid(node_id) do
    [{pid, _}] = Registry.lookup(Registry.NodeValues, node_id)
    pid
  end

  defp send_error_update({host, port}, module, param, error_report) do
    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "error_update:#{host}:#{port}",
      {:error_update, module, param, error_report}
    )
  end

  @error ["CommunicationFailed", "sensor unplugged", %{t: 1_700_000_200.0}]

  test "the node's SECoP check result is taken over when the background check is done",
       %{node_id: node_id, values_pid: pid} do
    {:ok, {%{uuid: uuid, check_result: nil}, _values}} = NodeValues.get_snapshot(node_id)
    result = %{"version" => "1.0", "result" => []}

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.secop_checks(),
      {:secop_check, uuid, result}
    )

    _ = :sys.get_state(pid)
    assert {:ok, {%{check_result: ^result}, _values}} = NodeValues.get_snapshot(node_id)
  end

  test "repeated error reports on status and value are stored and leave the node services running",
       %{node_id: node_id, values_pid: pid} do
    for _ <- 1..5, do: send_error_update(node_id, "temp", "status", @error)
    send_error_update(node_id, "temp", "value", @error)

    assert_receive {:value_updates, _,
                    %{
                      {"temp", "status"} => %{error_report: @error},
                      {"temp", "value"} => %{error_report: @error}
                    }},
                   1_000

    assert {:ok, %{error_report: @error}} = NodeValues.get_value(node_id, "temp", "status")
    assert values_pid(node_id) == pid
    assert NodeSupervisor.services_running?(node_id)
  end

  test "an error that came while the services were down is published at the start",
       %{node_id: node_id, values_pid: pid} do
    {:ok, :inserted} =
      SecantClient.NodeTable.insert(
        node_id,
        {:data_report, :temp, :value},
        {:error_report, @error}
      )

    Process.exit(pid, :kill)
    assert_receive {:value_updates, _, %{{"temp", "value"} => %{error_report: @error}}}, 5_000
  end

  test "a value is read without waiting for the process", %{node_id: node_id, values_pid: pid} do
    :sys.suspend(pid)
    assert {:ok, %{data_report: [1.0, _]}} = NodeValues.get_value(node_id, "temp", "value")
    assert {:error, :not_found} = NodeValues.get_value(node_id, "temp", "no such parameter")
    :sys.resume(pid)
  end

  test "one value and all values are the same after an update", %{node_id: node_id} do
    send_value_update(node_id, "temp", "value", [8.5, %{t: 1_700_000_800.0}])

    assert {:ok, %{"temp" => %{"value" => value} = temp}} = NodeValues.get_values(node_id)
    assert %{data_report: [8.5, _]} = value
    assert temp |> Map.keys() |> Enum.sort() == ["status", "target", "value"]
    assert {:ok, ^value} = NodeValues.get_value(node_id, "temp", "value")
  end

  test "nothing is found while the process is not there or still starting", %{node_id: node_id} do
    # or it starts them again
    :ok = stop_supervised(NodeManager)
    :ok = NodeSupervisor.stop_node_services(node_id)
    assert {:error, :not_found} = NodeValues.get_value(node_id, "temp", "value")

    # registered, but without a table yet
    start_supervised!({SecantService.FakeNodeValues, {node_id, %{}}})
    assert {:error, :not_found} = NodeValues.get_value(node_id, "temp", "value")
  end

  test "an error report without qualifiers is stored too", %{node_id: node_id} do
    send_error_update(node_id, "temp", "status", ["HardwareError", "no answer"])

    assert_receive {:value_updates, _,
                    %{{"temp", "status"} => %{error_report: ["HardwareError", "no answer"]}}}
  end

  test "an error report on an ordinary parameter is cleared by the next value",
       %{node_id: node_id} do
    send_error_update(node_id, "temp", "value", @error)
    assert_receive {:value_updates, _, %{{"temp", "value"} => %{error_report: @error}}}

    # a second batch: the publish timer is armed again after the first
    send_value_update(node_id, "temp", "value", [4.2, %{t: 1_700_000_300.0}])
    assert_receive {:value_updates, _, %{{"temp", "value"} => %{data_report: [4.2, _]}}}

    assert {:ok, value} = NodeValues.get_value(node_id, "temp", "value")
    refute Map.has_key?(value, :error_report)
    assert value.data_report == [4.2, %{t: 1_700_000_300.0}]
  end

  defp with_timestamp_publish_interval(ms, fun) do
    previous = Application.get_env(:secant_service, :values_timestamp_publish_interval)
    Application.put_env(:secant_service, :values_timestamp_publish_interval, ms)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:secant_service, :values_timestamp_publish_interval),
        else: Application.put_env(:secant_service, :values_timestamp_publish_interval, previous)
    end)

    fun.()
  end

  test "received_at is recorded separately when a reading omits t", %{node_id: node_id} do
    before_ms = System.system_time(:millisecond)
    send_value_update(node_id, "temp", "value", [2.5, %{}])

    assert_receive {:value_updates, _, %{{"temp", "value"} => processed}}
    assert processed.data_report == [2.5, %{}]
    assert is_integer(processed.received_at)
    assert processed.received_at >= before_ms
    refute Map.has_key?(Enum.at(processed.data_report, 1), :t)
    refute Map.has_key?(Enum.at(processed.data_report, 1), "t")
  end

  test "timestamp-only updates store fresh t in ETS immediately and throttle broadcasts", %{
    node_id: node_id,
    values_pid: pid
  } do
    with_timestamp_publish_interval(5_000, fn ->
      send_value_update(node_id, "temp", "value", [1.5, %{t: 1_700_000_400.0}])
      assert_receive {:value_updates, _, %{{"temp", "value"} => _}}

      # same value, newer timestamp within throttle window: stored in ETS, not broadcast
      send_value_update(node_id, "temp", "value", [1.5, %{t: 1_700_000_401.0}])
      _ = :sys.get_state(pid)

      assert {:ok, %{data_report: [1.5, %{t: 1_700_000_401.0}]}} =
               NodeValues.get_value(node_id, "temp", "value")

      refute_receive {:value_updates, _, %{{"temp", "value"} => _}}, 100

      # a substantive value change is NOT delayed by the timestamp throttle window
      send_value_update(node_id, "temp", "value", [1.6, %{t: 1_700_000_402.0}])

      assert_receive {:value_updates, _,
                      %{{"temp", "value"} => %{data_report: [1.6, %{t: 1_700_000_402.0}]}}}
    end)
  end

  test "timestamp-only updates are broadcast once the throttle window elapses, while identical t is suppressed",
       %{node_id: node_id} do
    with_timestamp_publish_interval(0, fn ->
      send_value_update(node_id, "temp", "value", [1.5, %{t: 1_700_000_400.0}])
      assert_receive {:value_updates, _, %{{"temp", "value"} => _}}

      # exact duplicate t is suppressed even with 0 ms throttle
      send_value_update(node_id, "temp", "value", [1.5, %{t: 1_700_000_400.0}])
      refute_receive {:value_updates, _, %{{"temp", "value"} => _}}, 100

      # newer t is forwarded
      send_value_update(node_id, "temp", "value", [1.5, %{t: 1_700_000_401.0}])

      assert_receive {:value_updates, _,
                      %{{"temp", "value"} => %{data_report: [1.5, %{t: 1_700_000_401.0}]}}}
    end)
  end

  test "an error repeated with only a new timestamp is throttled, and a changed error broadcasts immediately",
       %{node_id: node_id, values_pid: pid} do
    with_timestamp_publish_interval(5_000, fn ->
      send_error_update(node_id, "temp", "value", @error)
      assert_receive {:value_updates, _, %{{"temp", "value"} => _}}

      [cls, msg, _qualifiers] = @error
      send_error_update(node_id, "temp", "value", [cls, msg, %{t: 1_700_000_201.0}])
      _ = :sys.get_state(pid)

      assert {:ok, %{error_report: [^cls, ^msg, %{t: 1_700_000_201.0}]}} =
               NodeValues.get_value(node_id, "temp", "value")

      refute_receive {:value_updates, _, %{{"temp", "value"} => _}}, 100

      send_error_update(node_id, "temp", "value", [cls, "sensor broken", %{t: 1_700_000_202.0}])

      assert_receive {:value_updates, _,
                      %{{"temp", "value"} => %{error_report: [_, "sensor broken", _]}}}
    end)
  end

  # Runs `send_updates` while NodeValues is suspended, so all the updates are
  # handled back to back on resume, inside one publish interval. The interval
  # is longer than the test default, so a slow machine cannot split the batch.
  defp in_one_interval(pid, send_updates) do
    previous = Application.fetch_env!(:secant_service, :values_publish_interval)
    Application.put_env(:secant_service, :values_publish_interval, 200)
    on_exit(fn -> Application.put_env(:secant_service, :values_publish_interval, previous) end)
    :sys.suspend(pid)
    send_updates.()
    :sys.resume(pid)
  end

  test "a value and then an error inside one interval are published together",
       %{node_id: node_id, values_pid: pid} do
    in_one_interval(pid, fn ->
      send_value_update(node_id, "temp", "value", [6.0, %{t: 1_700_000_600.0}])
      send_error_update(node_id, "temp", "value", @error)
    end)

    assert_receive {:value_updates, _, batch}, 1_000
    assert %{data_report: [6.0, _], error_report: @error} = batch[{"temp", "value"}]
    assert {:ok, current} = NodeValues.get_value(node_id, "temp", "value")

    assert Map.take(current, [:data_report, :error_report]) ==
             Map.take(batch[{"temp", "value"}], [:data_report, :error_report])
  end

  test "an error and then a value inside one interval publish just the value",
       %{node_id: node_id, values_pid: pid} do
    in_one_interval(pid, fn ->
      send_error_update(node_id, "temp", "value", @error)
      send_value_update(node_id, "temp", "value", [7.0, %{t: 1_700_000_700.0}])
    end)

    assert_receive {:value_updates, _, batch}, 1_000
    assert %{data_report: [7.0, _]} = current = batch[{"temp", "value"}]
    refute Map.has_key?(current, :error_report)
  end

  test "changes are published in batches, latest per parameter",
       %{node_id: node_id, values_pid: pid} do
    in_one_interval(pid, fn ->
      for {v, t} <- [{1.0, 1}, {2.0, 2}, {3.0, 3}] do
        send_value_update(node_id, "temp", "value", [v, %{t: 1_700_000_500.0 + t}])
      end

      send_value_update(node_id, "temp", "target", [5.0, %{t: 1_700_000_504.0}])
    end)

    assert_receive {:value_updates, _, batch}, 1_000
    assert %{data_report: [3.0, _]} = batch[{"temp", "value"}]
    assert %{data_report: [5.0, _]} = batch[{"temp", "target"}]
    refute_receive {:value_updates, _, _}, 100
  end

  describe "a status that is not [code, text]" do
    test "malformed status reports read as unknown and recover on the next valid status",
         %{node_id: node_id, values_pid: pid} do
      for report <- [
            [nil, %{t: 1_700_000_300.0}],
            [5, %{t: 1_700_000_300.0}],
            [[100], %{}],
            [["idle", "ok"], %{}],
            5
          ] do
        send_value_update(node_id, "temp", "status", report)

        assert_receive {:value_updates, _, %{{"temp", "status"} => status}}
        assert %{stat_code: :unknown, stat_color: :unknown, data_report: ^report} = status
        assert values_pid(node_id) == pid

        send_value_update(node_id, "temp", "status", [[300, "ramping"], %{}])

        assert_receive {:value_updates, _,
                        %{{"temp", "status"} => %{stat_code: "BUSY", stat_color: :busy}}}
      end
    end

    test "does not keep the services of a node from starting" do
      node_id = unique_node_id()
      raw = raw_description("eq-#{elem(node_id, 1)}", @desc)
      table = seed_node_table(node_id, raw)
      # what NodeValues reads when it starts: the node's last status was null
      :ets.insert(table, {{:data_report, :temp, :status}, [nil, %{t: 1_700_000_300.0}]})

      state = node_state(node_id, raw)
      start_supervised!({FakeNodeStatem, {node_id, state, []}})
      broadcast("new_node", {:new_node, topic(node_id), state})

      assert_receive {:node_services_ready, ^node_id, _}, 5_000

      assert {:ok, %{stat_code: :unknown, data_report: [nil, _]}} =
               NodeValues.get_value(node_id, "temp", "status")
    end
  end

  describe "the log when the services of a node start without all values" do
    setup do
      Logger.put_module_level(NodeValues, :info)
      on_exit(fn -> Logger.delete_module_level(NodeValues) end)
    end

    test "has one line, and no warning, for a node that was not reached yet" do
      {{host, port}, log} = log_of_start_without([:value, :status, :target])

      assert [line] = lines_about(log, port)
      assert line =~ "[info] No values yet from #{host}:#{port}"
    end

    test "has one warning that names the parameters a connected node did not send" do
      {{host, port}, log} = log_of_start_without([:status, :target])

      assert [line] = lines_about(log, port)
      assert line =~ "[warning] No value from #{host}:#{port} for temp:status, temp:target"
    end

    test "has no line for a node with all values" do
      {{_host, port}, log} = log_of_start_without([])
      assert lines_about(log, port) == []
    end

    defp log_of_start_without(parameters) do
      node_id = unique_node_id()
      raw = raw_description("eq-#{elem(node_id, 1)}", @desc)
      table = seed_node_table(node_id, raw)
      for parameter <- parameters, do: :ets.delete(table, {:data_report, :temp, parameter})
      state = node_state(node_id, raw)
      start_supervised!({FakeNodeStatem, {node_id, state, []}})

      log =
        capture_log(fn ->
          broadcast("new_node", {:new_node, topic(node_id), state})
          assert_receive {:node_services_ready, ^node_id, _}, 5_000
        end)

      {node_id, log}
    end

    defp lines_about(log, port),
      do: log |> String.split("\n") |> Enum.filter(&(&1 =~ ":#{port}" and &1 =~ "No value"))
  end

  test "a status datainfo without the enum of codes names no code" do
    for datainfo <- [
          nil,
          %{},
          %{"type" => "enum", "members" => %{"IDLE" => 100}},
          %{"members" => [1]}
        ] do
      assert NodeValues.stat_code_lookup(100, datainfo) == :unknown
    end
  end

  test "a code the status enum does not list is named by its SECoP range" do
    datainfo = %{
      "type" => "tuple",
      "members" => [%{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}}, %{}]
    }

    assert NodeValues.stat_code_name(300, datainfo) == "BUSY"
    assert NodeValues.stat_code_name(301, datainfo) == "BUSY 301"
    assert NodeValues.stat_code_name(42, nil) == "DISABLED 42"
    assert NodeValues.stat_code_name(999, datainfo) == "999"

    assert %{stat_code: "WARN 251", stat_color: :warning} =
             NodeValues.process_data_report("status", [[251, "drifting"], %{}], datainfo)
  end

  test "a message it does not know leaves the node services running",
       %{node_id: node_id, values_pid: pid} do
    send(pid, :not_a_message_for_node_values)
    send(pid, {:value_update, "temp"})
    _ = :sys.get_state(pid)

    assert values_pid(node_id) == pid
    assert NodeSupervisor.services_running?(node_id)
  end
end
