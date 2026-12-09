defmodule SecantService.AcquisitionRecorderServicesTest do
  @moduledoc """
  The recorder within a session's node services: started from the stored
  description (frappy's `_get_data` included), and a crash of it disturbs
  neither the recording of values nor the recording spans.
  """
  use SecantService.NodeCase, async: false

  require Ash.Query

  alias SecantService.{AcquisitionRecorder, NodeDBWriter, RecordingTracker, SecNodes}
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

  defp child(node_id, id) do
    services = NodeSupervisor.get_services_pid(node_id)

    Enum.find_value(Supervisor.which_children(services), fn
      {^id, pid, _, _} when is_pid(pid) -> pid
      _ -> nil
    end)
  end

  defp cycles(uuid) do
    AcquisitionCycle
    |> Ash.Query.filter(sec_node_id == ^uuid)
    |> Ash.Query.load(:channel_roles)
    |> Ash.read!()
  end

  test "records a cycle of the stored description", %{node_id: node_id, uuid: uuid} do
    assert child(node_id, AcquisitionRecorder)

    send_value_update(node_id, "queue", "status", [[300, "running"], %{t: @t + 1}])
    send_value_update(node_id, "queue", "status", [[100, "done"], %{t: @t + 2}])

    eventually(fn -> match?([%{state: :done}], cycles(uuid)) end)

    assert [%{complete: true, sample_count: 3, channel_roles: ["t"]}] = cycles(uuid)
    assert [{:do, "queue_t", "_get_data", _}] = FakeNodeStatem.requests(node_id)
  end

  test "a crash of the recorder restarts only the recorder", %{node_id: node_id, uuid: uuid} do
    eventually(fn -> match?({:ok, %{}}, SecNodes.open_span(uuid)) end)
    {:ok, span} = SecNodes.open_span(uuid)

    recorder = child(node_id, AcquisitionRecorder)
    tracker = child(node_id, RecordingTracker)
    writer = child(node_id, NodeDBWriter)

    ref = Process.monitor(recorder)
    Process.exit(recorder, :kill)
    assert_receive {:DOWN, ^ref, :process, ^recorder, :killed}

    eventually(fn ->
      new = child(node_id, AcquisitionRecorder)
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
end
