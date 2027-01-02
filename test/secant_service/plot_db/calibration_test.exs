defmodule SecantService.PlotDB.CalibrationTest do
  @moduledoc "The calibration curves are built from the coefficients the node has sent."
  use SecantService.NodeCase, async: false

  alias SecantService.PlotDB

  @params ["value", "target", "target_limits", "_forward_calib_coeff", "_inverse_calib_coeff"]

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()
    connect_node(node_id, raw_description("eq-#{elem(node_id, 1)}", %{"mag" => @params}))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    send_value_update(node_id, "mag", "target_limits", [[0, 10], %{}])
    send_value_update(node_id, "mag", "_forward_calib_coeff", [[1.0, 2.0], %{}])
    send_value_update(node_id, "mag", "_inverse_calib_coeff", [[-0.5, 0.5], %{}])

    {:ok, {node, _values}} = NodeValues.get_snapshot(node_id)
    {:ok, node_id: node_id, module: Enum.find(node.modules, &(&1.name == "mag"))}
  end

  test "the curves follow the coefficients over the limits of the target", %{module: module} do
    assert %{plottable: true, fwd_coeffs: [1.0, 2.0], inv_coeffs: [-0.5, 0.5], option: option} =
             PlotDB.calibration_plot(module)

    forward = Enum.find(option.series, &(&1.name == "hardware value")).data
    assert [+0.0, 1.0] = List.first(forward)
    assert [10.0, 21.0] = List.last(forward)
  end

  test "there is no plot while the services of the node are not running",
       %{node_id: node_id, module: module} do
    # or it starts them again
    :ok = stop_supervised(NodeManager)
    :ok = NodeSupervisor.stop_node_services(node_id)
    assert PlotDB.calibration_plot(module) == PlotDB.not_plottable()
  end
end
