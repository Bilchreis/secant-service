defmodule SecantService.AcquisitionRecorderServicesTest do
  @moduledoc """
  The recorder within a session's node services: started from the stored
  description (frappy's `_get_data` included), and a crash of it disturbs
  neither the recording of values nor the recording spans.
  """
  use SecantService.NodeCase, async: false

  import SecantService.Generators, only: [put_env: 2]
  require Ash.Query

  alias SecantService.AcquisitionRecorder.{EndOfCycle, Finaliser, Incremental}
  alias SecantService.FinaliserJobs

  alias SecantService.{
    AcquisitionRecorder,
    BackoffSupervisor,
    NodeDBWriter,
    RecordingTracker,
    SecNodes
  }

  alias SecantService.SecNodes.AcquisitionCycle

  @t 1_700_000_100.0

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()

    raw =
      raw_description("eq-rec-#{elem(node_id, 1)}", %{
        "queue" => ["status"],
        "queue_t" => ["value", "status"]
      })
      |> update_in([:modules, :queue], fn m ->
        Map.merge(m, %{
          interface_classes: ["AcquisitionController"],
          acquisition_channels: %{t: "queue_t"}
        })
      end)
      |> update_in(
        [:modules, :queue_t],
        &Map.put(&1, :interface_classes, ["AcquisitionChannel", "Readable"])
      )
      |> put_in([:modules, :queue_t, :accessibles, :_get_data], %{
        description: "all samples",
        datainfo: %{
          type: "command",
          result: %{type: "array", maxlen: 100, members: %{type: "double", unit: "s"}}
        }
      })

    state = connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    FakeNodeStatem.set_reply(node_id, :do, fn {:do, module, command, _} ->
      {:done, module, command, [[0.0, 0.5, 1.0], %{t: @t}]}
    end)

    {:ok, node_id: node_id, uuid: state.uuid}
  end

  defp child(node_id, id) when is_tuple(node_id),
    do: node_id |> NodeSupervisor.get_services_pid() |> child(id)

  defp child(supervisor, id) do
    Enum.find_value(Supervisor.which_children(supervisor), fn
      {^id, pid, _, _} when is_pid(pid) -> pid
      _ -> nil
    end)
  end

  # the process that keeps a recorder running
  defp keeper(node_id, worker), do: node_id |> child(AcquisitionRecorder) |> child(worker)

  # nil while it is down
  defp recorder(node_id, worker \\ EndOfCycle),
    do: node_id |> keeper(worker) |> BackoffSupervisor.child()

  defp cycles(uuid) do
    AcquisitionCycle
    |> Ash.Query.filter(sec_node_id == ^uuid)
    |> Ash.Query.load(:channel_roles)
    |> Ash.read!()
  end

  test "records a cycle of the stored description", %{node_id: node_id, uuid: uuid} do
    assert recorder(node_id)

    send_value_update(node_id, "queue", "status", [[300, "running"], %{t: @t + 1}])
    send_value_update(node_id, "queue", "status", [[100, "done"], %{t: @t + 2}])

    eventually(fn -> match?([%{state: :done}], cycles(uuid)) end)

    assert [%{complete: true, sample_count: 3, channel_roles: ["t"]}] = cycles(uuid)
    assert [{:do, "queue_t", "_get_data", _}] = FakeNodeStatem.requests(node_id)
  end

  test "a crash of the recorder restarts only the recorder", %{node_id: node_id, uuid: uuid} do
    eventually(fn -> match?({:ok, %{}}, SecNodes.open_span(uuid)) end)
    {:ok, span} = SecNodes.open_span(uuid)

    recorder = recorder(node_id)
    tracker = child(node_id, RecordingTracker)
    writer = child(node_id, NodeDBWriter)

    ref = Process.monitor(recorder)
    Process.exit(recorder, :kill)
    assert_receive {:DOWN, ^ref, :process, ^recorder, :killed}

    eventually(fn ->
      new = recorder(node_id)
      is_pid(new) and new != recorder
    end)

    assert child(node_id, RecordingTracker) == tracker
    assert child(node_id, NodeDBWriter) == writer
    assert {:ok, %{id: span_id, ended_at: nil}} = SecNodes.open_span(uuid)
    assert span_id == span.id

    # the writer still records values
    [value] =
      uuid
      |> SecNodes.parameters_of_node!()
      |> Enum.filter(&(&1.module.name == "queue_t" and &1.name == "value"))

    send_value_update(node_id, "queue_t", "value", [5.0, %{t: @t + 10}])
    send(writer, :flush_parameter_batch)

    eventually(fn ->
      value.id |> SecNodes.readings!() |> Enum.any?(&(&1.value_float == 5.0))
    end)
  end

  # a controller "queue" whose channel "queue_t" has `_get_data_since`
  defp incremental_description(node_id) do
    matrix = %{
      type: "matrix",
      elementtype: "<f8",
      names: ["sample"],
      maxlen: [100]
    }

    since = %{
      type: "struct",
      members: %{
        acquisition: %{type: "double"},
        start: %{type: "int"},
        total: %{type: "int"},
        complete: %{type: "bool"},
        data: %{matrix | maxlen: [10]}
      }
    }

    raw_description("eq-inc-#{elem(node_id, 1)}", %{
      "queue" => ["status"],
      "queue_t" => ["value", "status"]
    })
    |> update_in([:modules, :queue], fn m ->
      Map.merge(m, %{
        interface_classes: ["AcquisitionController"],
        acquisition_channels: %{t: "queue_t"}
      })
    end)
    |> update_in(
      [:modules, :queue_t],
      &Map.put(
        &1,
        :interface_classes,
        ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"]
      )
    )
    |> put_in([:modules, :queue_t, :accessibles, :_get_data], %{
      description: "all",
      datainfo: %{type: "command", result: matrix}
    })
    |> put_in([:modules, :queue_t, :accessibles, :_get_data_since], %{
      description: "since",
      datainfo: %{type: "command", argument: %{type: "int"}, result: since}
    })
  end

  # Makes the recorder crash at every start, until `:acquisition_read_unfinished`
  # is gone again
  defp break_recorder(node_id, worker, controller \\ "queue") do
    test_pid = self()

    put_env(:acquisition_read_unfinished, fn _uuid ->
      send(test_pid, :started)
      # not a whole cycle
      {:ok, [%{controller: controller}]}
    end)

    node_id |> recorder(worker) |> Process.exit(:kill)
  end

  # logs the crashes
  @tag :capture_log
  test "a recorder that crashes at every start stops nothing else, and comes back",
       %{node_id: node_id, uuid: uuid} do
    services = NodeSupervisor.get_services_pid(node_id)
    before = Supervisor.which_children(services)
    keeper = keeper(node_id, EndOfCycle)

    send_value_update(node_id, "queue", "status", [[300, "running"], %{t: @t + 1}])
    eventually(fn -> match?([%{state: :open}], cycles(uuid)) end)
    [%{id: cycle_id}] = cycles(uuid)
    break_recorder(node_id, EndOfCycle)

    # more than the restarts of a supervisor: the last after 100 + 200 + 400 ms
    for _ <- 1..5, do: assert_receive(:started, 5_000)

    assert NodeSupervisor.get_services_pid(node_id) == services
    assert Supervisor.which_children(services) == before
    assert keeper(node_id, EndOfCycle) == keeper
    # the finaliser leaves its cycles alone meanwhile
    refute Finaliser.recorder_ready?(uuid, "queue")

    Application.delete_env(:secant_service, :acquisition_read_unfinished)
    eventually(fn -> Finaliser.recorder_ready?(uuid, "queue") end, 10_000)
    send_value_update(node_id, "queue", "status", [[100, "done"], %{t: @t + 2}])
    eventually(fn -> match?([%{state: :done, complete: true}], cycles(uuid)) end)
    assert [%{id: ^cycle_id}] = cycles(uuid)
  end

  # logs the crashes
  @tag :capture_log
  test "an acquisition that came and went while the recorder was down is fetched" do
    node_id = unique_node_id()
    state = connect_node(node_id, incremental_description(node_id))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    send_value_update(node_id, "queue", "status", [[100, "idle"], %{t: @t}])
    eventually(fn -> Finaliser.recorder_ready?(state.uuid, "queue") end)

    break_recorder(node_id, {Incremental, "queue"})
    for _ <- 1..3, do: assert_receive(:started, 5_000)

    FakeNodeStatem.set_reply(node_id, :do, fn {:do, "queue_t", "_get_data_since", _} ->
      data = %{"blob" => Base.encode64(<<0.0::float-little-64, 0.5::float-little-64>>), len: [2]}
      reply = %{acquisition: @t + 1, start: 0, total: 2, complete: true, data: data}
      {:done, "queue_t", "_get_data_since", [reply, %{t: @t + 1}]}
    end)

    send_value_update(node_id, "queue", "status", [[300, "running"], %{t: @t + 1}])
    send_value_update(node_id, "queue", "status", [[100, "done"], %{t: @t + 2}])
    Application.delete_env(:secant_service, :acquisition_read_unfinished)

    eventually(
      fn ->
        FinaliserJobs.run()
        match?([%{state: :done, complete: true, sample_count: 2}], cycles(state.uuid))
      end,
      10_000
    )
  end

  test "stopping the node services ends the recorder before it returns", %{node_id: node_id} do
    recorder = recorder(node_id)
    ref = Process.monitor(recorder)
    NodeSupervisor.stop_node_services(node_id)
    assert_received {:DOWN, ^ref, :process, ^recorder, :shutdown}
  end

  @tag :capture_log
  test "a mixed node supervises end-of-cycle and incremental controllers separately" do
    node_id = unique_node_id()

    matrix = %{
      type: "matrix",
      elementtype: "<f8",
      names: ["sample"],
      maxlen: [100]
    }

    since = %{
      type: "struct",
      members: %{
        acquisition: %{type: "double"},
        start: %{type: "int"},
        total: %{type: "int"},
        complete: %{type: "bool"},
        data: %{matrix | maxlen: [10]}
      }
    }

    raw =
      raw_description("eq-mixed-#{elem(node_id, 1)}", %{
        "eoc_ctrl" => ["status"],
        "eoc_t" => ["value", "status"],
        "inc_ctrl" => ["status"],
        "inc_t" => ["value", "status"]
      })
      |> update_in([:modules, :eoc_ctrl], fn m ->
        Map.merge(m, %{
          interface_classes: ["AcquisitionController"],
          acquisition_channels: %{t: "eoc_t"}
        })
      end)
      |> update_in(
        [:modules, :eoc_t],
        &Map.put(&1, :interface_classes, ["AcquisitionChannel", "Readable"])
      )
      |> put_in([:modules, :eoc_t, :accessibles, :_get_data], %{
        description: "all",
        datainfo: %{
          type: "command",
          result: %{type: "array", maxlen: 100, members: %{type: "double", unit: "s"}}
        }
      })
      |> update_in([:modules, :inc_ctrl], fn m ->
        Map.merge(m, %{
          interface_classes: ["AcquisitionController"],
          acquisition_channels: %{t: "inc_t"}
        })
      end)
      |> update_in(
        [:modules, :inc_t],
        &Map.put(
          &1,
          :interface_classes,
          ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"]
        )
      )
      |> put_in([:modules, :inc_t, :accessibles, :_get_data], %{
        description: "all",
        datainfo: %{type: "command", result: matrix}
      })
      |> put_in([:modules, :inc_t, :accessibles, :_get_data_since], %{
        description: "since",
        datainfo: %{type: "command", argument: %{type: "int"}, result: since}
      })

    state = connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    child_ids =
      node_id
      |> child(AcquisitionRecorder)
      |> Supervisor.which_children()
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    assert child_ids == [EndOfCycle, {Incremental, "inc_ctrl"}]

    # one that crashes at every start leaves the other alone: the cycle of its
    # controller below is recorded meanwhile
    eventually(fn -> Finaliser.recorder_ready?(state.uuid, "eoc_ctrl") end)
    # killed while it reads, it would take the connection of this test with it
    eventually(fn -> Finaliser.recorder_ready?(state.uuid, "inc_ctrl") end)
    end_of_cycle = recorder(node_id)
    break_recorder(node_id, {Incremental, "inc_ctrl"}, "inc_ctrl")
    for _ <- 1..4, do: assert_receive(:started, 5_000)

    blob = <<0.0::float-little-64, 0.5::float-little-64>>

    FakeNodeStatem.set_reply(node_id, :do, fn
      {:do, "eoc_t", "_get_data", _} ->
        {:done, "eoc_t", "_get_data", [[0.0, 1.0], %{t: @t}]}

      {:do, "inc_t", "_get_data_since", _} ->
        {:done, "inc_t", "_get_data_since",
         [
           %{
             acquisition: @t + 1,
             start: 0,
             total: 2,
             complete: true,
             data: %{"blob" => Base.encode64(blob), len: [2]}
           },
           %{t: @t + 1}
         ]}
    end)

    send_value_update(node_id, "eoc_ctrl", "status", [[300, "running"], %{t: @t + 1}])
    send_value_update(node_id, "eoc_ctrl", "status", [[100, "done"], %{t: @t + 2}])
    eventually(fn -> match?([%{state: :done}], cycles(state.uuid)) end)
    assert recorder(node_id) == end_of_cycle
    refute Finaliser.recorder_ready?(state.uuid, "inc_ctrl")

    Application.delete_env(:secant_service, :acquisition_read_unfinished)
    eventually(fn -> Finaliser.recorder_ready?(state.uuid, "inc_ctrl") end, 10_000)
    send_value_update(node_id, "inc_ctrl", "status", [[300, "running"], %{t: @t + 1}])
    send_value_update(node_id, "inc_ctrl", "status", [[100, "done"], %{t: @t + 2}])

    eventually(fn ->
      FinaliserJobs.run()
      cs = cycles(state.uuid)
      length(cs) == 2 and Enum.all?(cs, &(&1.state == :done))
    end)

    by_ctrl = Map.new(cycles(state.uuid), &{&1.controller, &1})
    assert %{complete: true, sample_count: 2, acquisition: nil} = by_ctrl["eoc_ctrl"]
    assert %{complete: true, sample_count: 2, acquisition: acq} = by_ctrl["inc_ctrl"]
    assert acq == @t + 1
  end

  @tag :capture_log
  test "archiving a session via NodeManager finalises its orphaned chunks" do
    node_id = unique_node_id()

    state = connect_node(node_id, incremental_description(node_id))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    blob = <<0.0::float-little-64, 0.5::float-little-64, 1.0::float-little-64>>

    FakeNodeStatem.set_reply(node_id, :do, fn {:do, "queue_t", "_get_data_since", _} ->
      {:done, "queue_t", "_get_data_since",
       [
         %{
           acquisition: @t + 1,
           start: 0,
           total: 3,
           complete: false,
           data: %{"blob" => Base.encode64(blob), len: [3]}
         },
         %{t: @t + 1}
       ]}
    end)

    send_value_update(node_id, "queue", "status", [[300, "running"], %{t: @t + 1}])

    eventually(fn ->
      match?([%{state: :open, sample_count: 3}], cycles(state.uuid))
    end)

    [%{id: cycle_id}] = cycles(state.uuid)
    assert SecNodes.acquisition_chunks!(cycle_id) != []

    # Removing the node and syncing retires its services and archives the session,
    # which has its cycles looked for
    remove_node(node_id)
    assert :ok == NodeManager.sync_nodes!()

    FinaliserJobs.run()

    assert [%{state: :done, sample_count: 3, channel_roles: ["t"]}] = cycles(state.uuid)
    assert SecNodes.acquisition_chunks!(cycle_id) == []
  end
end
