defmodule SecantService.RuntimeSystemsRecordingTest do
  @moduledoc """
  Reloading the system definitions directory, successfully or not, leaves a
  recording node alone: same service processes, no reading lost.
  """
  use SecantService.NodeCase, async: false

  import ExUnit.CaptureIO

  alias SecantService.SecNodes
  alias SecantServiceWeb.RuntimeSystems
  alias SecantServiceWeb.Systems.Loader

  @moduletag :tmp_dir
  @moduletag :capture_log

  setup do
    RuntimeSystems.setup_cleanup()
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()

    state =
      connect_node(node_id, raw_description("eq-#{elem(node_id, 1)}", %{"temp" => ["value"]}))

    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    temp =
      state.uuid
      |> SecNodes.parameters_of_node!()
      |> Enum.find(&(&1.module.name == "temp" and &1.name == "value"))

    {:ok, node_id: node_id, uuid: state.uuid, temp: temp}
  end

  defp services, do: DynamicSupervisor.which_children(SecantService.NodeSupervisor)

  test "a node keeps recording across a successful and a failed reload", ctx do
    %{node_id: node_id, uuid: uuid, temp: temp, tmp_dir: dir} = ctx
    RuntimeSystems.definition(dir, card: "card")
    start_supervised!({Loader, dir: dir, poll_ms: false})
    before = services()

    send_value_update(node_id, "temp", "value", [2.0, %{t: 1_700_000_101.0}])
    assert {:ok, _} = Loader.reload()
    send_value_update(node_id, "temp", "value", [3.0, %{t: 1_700_000_102.0}])

    RuntimeSystems.write(
      dir,
      "broken.ex",
      "defmodule RuntimeSystemsTest.Broken, do: def(f, do: nope)\n"
    )

    {result, _stderr} = with_io(:stderr, fn -> Loader.reload() end)
    assert {:error, _} = result
    send_value_update(node_id, "temp", "value", [4.0, %{t: 1_700_000_103.0}])

    assert services() == before

    [{writer, _}] = Registry.lookup(Registry.NodeDBWriter, uuid)
    send(writer, :flush_parameter_batch)

    # the initial reading and the three sent around the reloads
    eventually(fn -> length(SecNodes.readings!(temp.id)) == 4 end)
  end
end
