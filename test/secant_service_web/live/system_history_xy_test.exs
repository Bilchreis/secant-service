defmodule SecantServiceWeb.SystemHistoryXYPlots do
  @moduledoc """
  The x–y plot widget in the historical view of a recorded session: the
  segment in force at the chosen time, up to that time, following the time
  as it moves (two quick moves end with the second), the window ending at
  the chosen time without a segment, and no live reports.
  """
  use SecantService.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.XYPlots

  @endpoint SecantServiceWeb.Endpoint

  setup do
    previous = Application.fetch_env(:secant_service, :systems)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Application.put_env(:secant_service, :systems, [XYPlots])
    :ok
  end

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)
  defp ms(iso), do: DateTime.to_unix(at(iso), :millisecond)

  # A session recorded 10:00–12:00: run 1 from 10:00, run 2 from 11:00;
  # x, y and the setpoint's value every 10 minutes from 10:00 (x = minutes
  # / 100, y = minutes, setpoint = minutes / 10), its target 7.0 at 10:00.
  defp session do
    modules = ~w(x y series segment loop setpoint)

    node =
      generate(
        sec_node(
          custom_properties: %{
            "systems" => %{
              "xy1" => %{
                "system" => "XYPlots:0",
                "modules" => Map.new(modules, &{&1, "xy_#{&1}"})
              }
            }
          }
        )
      )

    module = fn name ->
      generate(
        sec_module(sec_node_id: node.uuid, name: "xy_#{name}", interface_classes: ["Readable"])
      )
    end

    [x, y, series, segment, loop, setpoint] = Enum.map(modules, module)
    double = %{"type" => "double"}

    p = %{
      x: generate(parameter(name: "value", module_id: x.id, datainfo: double)),
      y: generate(parameter(name: "value", module_id: y.id, datainfo: double)),
      segment:
        generate(parameter(name: "value", module_id: segment.id, datainfo: %{"type" => "int"})),
      setpoint: generate(parameter(name: "value", module_id: setpoint.id, datainfo: double)),
      target: generate(parameter(name: "target", module_id: setpoint.id, datainfo: double))
    }

    _ = generate(parameter(name: "value", module_id: series.id, datainfo: %{"type" => "int"}))
    _ = generate(parameter(name: "value", module_id: loop.id, datainfo: double))

    readings =
      [
        {p.segment, 1, "2026-03-02T10:00:00Z"},
        {p.segment, 2, "2026-03-02T11:00:00Z"},
        {p.target, 7.0, "2026-03-02T10:00:00Z"}
      ] ++
        for m <- 0..110//10,
            {param, v} <- [{p.x, m / 100}, {p.y, m * 1.0}, {p.setpoint, m / 10}] do
          {param, v, DateTime.to_iso8601(DateTime.add(at("2026-03-02T10:00:00Z"), m, :minute))}
        end

    rows = for {param, v, t} <- readings, do: Storage.to_row(v, param, at(t), %{})
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    {:ok, _} =
      SecNodes.record_span(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        started_at: at("2026-03-02T10:00:00Z"),
        alive_until: at("2026-03-02T12:00:00Z"),
        ended_at: at("2026-03-02T12:00:00Z"),
        end_reason: :stopped
      })

    node
  end

  defp open(node, query) do
    path = "/browse/node/#{node.uuid}/systems/xy1?" <> URI.encode_query(query)
    {:ok, view, _html} = live(build_conn(), path)
    render_async(view, 2_000)
    view
  end

  defp sys(view), do: :sys.get_state(view.pid).socket.assigns.sys

  defp scrub(view, iso) do
    t = ms(iso)
    render_hook(view, "scrub", %{"at" => t})
    assert_push_event(view, "sv-cursor", %{at: ^t}, 2_000)
  end

  defp points(%{series: series}), do: Enum.flat_map(series, & &1.points)

  test "shows the run in force at the chosen time up to then, and follows the time" do
    view = open(session(), at: "2026-03-02T10:25:00Z")
    id = Widgets.xy_plot_id(sys(view), "x", "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    render_async(view, 2_000)

    # run 1 up to 10:25
    assert_push_event(view, "xy-data-" <> ^id, data, 2_000)
    assert points(data) == [[0.0, 0.0], [0.1, 10.0], [0.2, 20.0]]

    # two quick moves: the plot ends with the second, run 2 up to 11:35
    scrub(view, "2026-03-02T10:45:00Z")
    scrub(view, "2026-03-02T11:35:00Z")
    render_async(view, 2_000)

    assert_push_event(
      view,
      "xy-data-" <> ^id,
      %{series: [%{points: [[0.6, 60.0] | _]}]} = data,
      2_000
    )

    assert points(data) == [[0.6, 60.0], [0.7, 70.0], [0.8, 80.0], [0.9, 90.0]]
    render_async(view, 2_000)
    data_event = "xy-data-" <> id
    %{proxy: {ref, _topic, _}} = view
    refute_receive {^ref, {:push_event, ^data_event, _}}

    # a recorded plot takes no live reports
    send(view.pid, {:plot_data, [{"xy_x", "value", [[1.0, %{t: 1.0}]]}]})
    render(view)
    add = "xy-add-" <> id
    refute_receive {^ref, {:push_event, ^add, _}}
  end

  test "without a segment, the window ends at the chosen time" do
    view = open(session(), at: "2026-03-02T10:25:00Z")

    # 600 s before 10:25: only 10:20 (10:10 lies at the window's start, outside)
    log = Widgets.xy_plot_id(sys(view), "setpoint", "y")
    view |> with_target("#" <> log) |> render_hook("xy-ready", %{})
    render_async(view, 2_000)
    assert_push_event(view, "xy-data-" <> ^log, data, 2_000)
    assert points(data) == [[2.0, 20.0]]

    # an hour before 10:25, as-of within 5 s: the target of 10:00 pairs
    # with y of 10:00 only
    asof = Widgets.xy_plot_id(sys(view), {"setpoint", "target"}, "y")
    view |> with_target("#" <> asof) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^asof, data, 2_000)
    assert points(data) == [[7.0, 0.0]]
  end
end
