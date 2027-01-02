defmodule SecantService.NodeServicesTest do
  @moduledoc """
  How far a crash of one process of a node's services reaches. For the
  acquisition recorder see `SecantService.AcquisitionRecorderServicesTest`.
  """
  use SecantService.NodeCase, async: false

  require Ash.Query

  alias SecantService.NodeDBWriter
  alias SecantService.RecordingTracker
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantService.SecNodes.RecordingSpan
  alias SecantService.Topics

  @moduletag :capture_log

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
    node_id = unique_node_id()
    state = connect_node(node_id, raw_description("eq", %{"temp" => ["value", "status"]}))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    {:ok, node_id: node_id, uuid: state.uuid}
  end

  defp child(node_id, id) do
    {^id, pid, _, _} =
      node_id
      |> NodeSupervisor.get_services_pid()
      |> Supervisor.which_children()
      |> List.keyfind(id, 0)

    pid
  end

  defp plot_cache(node_id) do
    eventually(fn ->
      case Registry.lookup(Registry.PlotCache, node_id) do
        [{pid, _}] -> Process.alive?(pid) && pid
        [] -> nil
      end
    end)
  end

  test "a plot cache that keeps crashing leaves the recording alone", ctx do
    %{node_id: node_id, uuid: uuid} = ctx
    spans = Ash.Query.filter(RecordingSpan, sec_node_id == ^uuid)
    recording = fn -> for id <- [NodeDBWriter, RecordingTracker], do: child(node_id, id) end

    [span] = eventually(fn -> with [] <- Ash.read!(spans), do: nil end)
    before = recording.()

    # one crash more than a supervisor allows, each with a value after it
    for i <- 1..4 do
      pid = plot_cache(node_id)
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}
      send_value_update(node_id, "temp", "value", [i * 1.0, %{t: 1_700_000_000.0 + i}])
    end

    # it publishes again
    plot_cache(node_id)
    # it is registered before it has subscribed to the values
    :ok = PlotCache.flush(node_id)
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.plot_data(node_id))
    send_value_update(node_id, "temp", "value", [5.0, %{t: 1_700_000_005.0}])
    :ok = PlotCache.flush(node_id)
    assert_receive {:plot_data, {^node_id, _uuid}, [{"temp", "value", [[5.0, _]]}]}

    assert recording.() == before
    assert [%{ended_at: nil} = same] = Ash.read!(spans)
    assert same.id == span.id

    %{id: temp} = uuid |> SecNodes.parameters_of_node!() |> Enum.find(&(&1.name == "value"))

    # with the value the node had at the start
    eventually(fn ->
      # not taken while another write is running
      send(child(node_id, NodeDBWriter), :flush_parameter_batch)

      temp |> SecNodes.readings!() |> Enum.map(&Storage.raw_value/1) |> Enum.sort() ==
        [1.0, 1.0, 2.0, 3.0, 4.0, 5.0]
    end)
  end
end
