defmodule SecantServiceWeb.SystemViewXYLiveTest do
  @moduledoc """
  The x–y plot widget in a live system view: the plots of each case and
  "No plot" where a quantity does not resolve, the recorded points of the
  current segment, and the live reports the page forwards to each plot
  (exact pairs across batches, a segment change, as-of against a
  setpoint's target, two members of one struct).
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Module
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.XYPlots

  setup %{conn: conn} do
    previous = Application.fetch_env(:secant_service, :systems)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Application.put_env(:secant_service, :systems, [XYPlots])
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()
    {:ok, conn: conn, node_id: node_id, path: ~p"/systems/#{topic(node_id)}/xy1"}
  end

  defp connect(ctx) do
    node_id = ctx.node_id
    connect_node(node_id, xy_description(node_id))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  defp open(ctx) do
    {:ok, view, _html} = live(ctx.conn, ctx.path)
    render_async(view, 2_000)
    view
  end

  defp sys(view), do: :sys.get_state(view.pid).socket.assigns.sys
  defp id(view, x, y), do: Widgets.xy_plot_id(sys(view), x, y)

  # the hook announces itself and gets the loaded points
  defp ready(view, id) do
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^id, data, 2_000)
    data
  end

  # live reports are stamped now, after what the plot loaded
  defp now, do: System.os_time(:microsecond) / 1_000_000

  defp batch(view, reports) do
    %{node: node} = :sys.get_state(view.pid).socket.assigns
    send(view.pid, {:plot_data, {node.node_id, node.uuid}, reports})
    render(view)
  end

  test "draws each case, and no plot where x or y does not resolve", ctx do
    connect(ctx)
    view = open(ctx)

    main = id(view, "x", "y")

    assert has_element?(
             view,
             ~s(##{main}[phx-hook="XYChart"][data-x-name="xy_x"][data-x-unit="V"])
           )

    assert has_element?(
             view,
             ~s(##{main}[data-y-name="xy_y"][data-y-unit="A"][data-y-scale="linear"])
           )

    loop = id(view, {"loop", "value", "field"}, {"loop", "value", "moment"})
    assert has_element?(view, ~s(##{loop}[data-x-name="xy_loop field"][data-x-unit="T"]))

    setpoint = id(view, {"setpoint", "target"}, "y")
    assert has_element?(view, ~s(##{setpoint}[data-x-name="xy_setpoint target"]))

    assert has_element?(view, ~s(##{id(view, "setpoint", "y")}[data-y-scale="log"]))

    # the box names only what does not resolve
    for {x, y, missing} <- [
          {"absent", "y", "absent"},
          {"x", {"loop", "value", "label"}, "loop.value.label"}
        ] do
      no_plot = id(view, x, y)
      assert has_element?(view, "##{no_plot}", "No plot for #{missing}")
      refute has_element?(view, "##{no_plot}", " / ")
      refute has_element?(view, ~s(##{no_plot}[phx-hook]))
    end
  end

  test "loads the recorded points of the current segment, one line per series", ctx do
    connect(ctx)
    {:ok, {node, _}} = SecantService.NodeValues.get_snapshot(ctx.node_id)

    param = fn module, name ->
      node.modules |> Enum.find(&(&1.name == module)) |> Module.get_parameter(name)
    end

    now = System.os_time(:microsecond) / 1_000_000

    readings =
      [
        # run 1, then run 2 from 50 s ago; the series turns down 30 s ago
        {param.("xy_segment", "value"), 1, now - 100},
        {param.("xy_segment", "value"), 2, now - 50},
        {param.("xy_series", "value"), 0, now - 100},
        {param.("xy_series", "value"), 1, now - 30}
      ] ++
        for s <- [80, 40, 20], m <- [{"xy_x", s / 100}, {"xy_y", s * 1.0}] do
          {module, v} = m
          {param.(module, "value"), v, now - s}
        end

    rows = for {p, v, t} <- readings, do: Storage.to_row(v, p, t, %{})
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    view = open(ctx)
    main = id(view, "x", "y")
    render_async(view, 2_000)

    # the point of run 1 (80 s ago) is not shown
    assert %{
             series: [
               %{name: "xy_series up", points: [[0.4, 40.0]]},
               %{name: "xy_series down", points: [[0.2, 20.0]]}
             ]
           } =
             ready(view, main)
  end

  test "takes its quantities' live reports: pairs across batches, resets on a new segment", ctx do
    connect(ctx)
    view = open(ctx)
    main = id(view, "x", "y")
    loop = id(view, {"loop", "value", "field"}, {"loop", "value", "moment"})
    render_async(view, 2_000)
    assert %{series: []} = ready(view, main)
    t = now()

    batch(view, [
      {"xy_segment", "value", [[5, %{t: t}]]},
      {"xy_series", "value", [[1, %{t: t}]]},
      {"xy_x", "value", [[0.1, %{t: t}], [0.2, %{t: t + 1}]]},
      {"xy_y", "value", [[10.0, %{t: t}]]}
    ])

    # the first segment reading starts a segment
    assert_push_event(view, "xy-reset-" <> ^main, %{})

    assert_push_event(view, "xy-add-" <> ^main, %{
      series: [%{name: "xy_series down", points: [[0.1, 10.0]]}]
    })

    # the partner of the second x comes in the next batch
    batch(view, [{"xy_y", "value", [[20.0, %{t: t + 1}]]}])
    assert_push_event(view, "xy-add-" <> ^main, %{series: [%{points: [[0.2, 20.0]]}]})

    # a new run
    batch(view, [{"xy_segment", "value", [[6, %{t: t + 2}]]}])
    assert_push_event(view, "xy-reset-" <> ^main, %{})

    # the struct's plot got none of these reports
    %{proxy: {ref, _topic, _}} = view
    add = "xy-add-" <> loop
    refute_receive {^ref, {:push_event, ^add, _}}
  end

  test "a load adds what the node's writer has not stored yet; reports before the hook is ready follow",
       ctx do
    connect(ctx)
    {:ok, {node, _}} = SecantService.NodeValues.get_snapshot(ctx.node_id)

    ids =
      for name <- ["xy_x", "xy_y"],
          do:
            node.modules
            |> Enum.find(&(&1.name == name))
            |> Module.get_parameter("value")
            |> Map.fetch!(:id)

    # the writer stores every 10 s: these are only in its buffer, unless its
    # first write takes them along
    initial_written(node.uuid)
    t = now()
    send_value_update(ctx.node_id, "xy_x", "value", [0.5, %{"t" => t}])
    send_value_update(ctx.node_id, "xy_y", "value", [5.0, %{"t" => t}])
    eventually(fn -> length(SecantService.NodeDBWriter.pending(node.uuid, ids)) == 2 end)

    view = open(ctx)
    main = id(view, "x", "y")
    render_async(view, 2_000)

    # a batch before the hook is ready waits for the loaded points; it
    # carries the writer's readings again, as the page's batches do
    batch(view, [
      {"xy_x", "value", [[0.5, %{t: t}], [0.6, %{t: t + 1}]]},
      {"xy_y", "value", [[5.0, %{t: t}], [6.0, %{t: t + 1}]]}
    ])

    # the database has nothing; the writer's readings follow the loaded
    # points, then what is new in the waiting batch
    assert %{series: []} = ready(view, main)
    assert_push_event(view, "xy-add-" <> ^main, %{series: [%{points: [[0.5, 5.0]]}]})
    assert_push_event(view, "xy-add-" <> ^main, %{series: [%{points: [[0.6, 6.0]]}]})
  end

  test "loads again once the live points pass 20 000", ctx do
    connect(ctx)
    view = open(ctx)
    main = id(view, "x", "y")
    render_async(view, 2_000)
    assert %{keep: false} = ready(view, main)
    t = now()
    reports = for i <- 0..20_000, do: [i * 1.0, %{t: t + i / 1000}]
    batch(view, [{"xy_x", "value", reports}, {"xy_y", "value", reports}])

    assert_push_event(view, "xy-add-" <> ^main, %{series: [%{points: points}]}, 2_000)
    assert length(points) == 20_001
    render_async(view, 2_000)
    # a reload of the same plot: the chart keeps its zoom
    assert_push_event(view, "xy-data-" <> ^main, %{series: _, keep: true}, 2_000)
  end

  test "pairs as-of against a setpoint's target, and two members of one struct", ctx do
    connect(ctx)
    view = open(ctx)
    setpoint = id(view, {"setpoint", "target"}, "y")
    loop = id(view, {"loop", "value", "field"}, {"loop", "value", "moment"})
    render_async(view, 2_000)
    ready(view, setpoint)
    ready(view, loop)
    t = now()

    batch(view, [
      {"xy_setpoint", "target", [[5.0, %{t: t}]]},
      {"xy_y", "value", [[1.0, %{t: t + 1}], [2.0, %{t: t + 9}]]},
      {"xy_loop", "value", [[%{field: 0.1, moment: 2.0, label: "a"}, %{t: t}]]}
    ])

    # the y 9 s after the target is beyond the 5 s tolerance
    assert_push_event(view, "xy-add-" <> ^setpoint, %{series: [%{points: [[5.0, 1.0]]}]})
    assert_push_event(view, "xy-add-" <> ^loop, %{series: [%{points: [[0.1, 2.0]]}]})
  end
end
