defmodule SecantServiceWeb.SystemHistoryXYTest do
  @moduledoc """
  The x–y plot widget in the historical view of a recorded session: the
  run of the segment in force at the chosen time, loaded as a whole for the
  browser to move along (two quick moves end with the second), the window
  ending at the chosen time without a segment, and no live reports.
  """
  use SecantServiceWeb.ConnCase, async: false

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.XYPlots

  setup do
    put_env(:systems, [XYPlots])
    # no load counts as made in passing
    put_env(:xy_plot_passing_ms, 0)
    :ok
  end

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)
  defp ms(iso), do: DateTime.to_unix(at(iso), :millisecond)

  # A session recorded 10:00–12:00: run 1 from 10:00, run 2 from 11:00;
  # x, y and the setpoint's value every 10 minutes from 10:00 (x = minutes
  # / 100, y = minutes, setpoint = minutes / 10), its target 7.0 at 10:00.
  # `extra`: this many seconds of readings of x and y in run 2, from 11:00:01.5.
  defp session(extra \\ nil) do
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

    fast =
      for s <- if(extra, do: 0..extra, else: []), param <- [p.x, p.y] do
        {param, 1.0, DateTime.to_iso8601(DateTime.add(at("2026-03-02T11:00:01.500Z"), s))}
      end

    rows = for {param, v, t} <- readings ++ fast, do: Storage.to_row(v, param, at(t), %{})
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    record_span!(node, at("2026-03-02T10:00:00Z"), at("2026-03-02T12:00:00Z"))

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

  # what the browser draws for the time `iso` of the points it was given
  defp shown(%{series: series, recorded: recorded}, iso) do
    at = ms(iso)
    assert recorded.from <= at and at <= recorded.to
    since = if recorded.window, do: at - recorded.window - recorded.origin, else: -1

    for %{points: points} <- series,
        [x, y, t] <- points,
        t > since and t <= at - recorded.origin,
        do: [x, y]
  end

  test "shows the run in force at the chosen time up to then, and follows the time" do
    node = session()
    view = open(node, at: "2026-03-02T10:25:00Z")
    id = Widgets.xy_plot_id(sys(view), "x", "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    render_async(view, 2_000)

    # run 1 up to 10:25
    assert_push_event(view, "xy-data-" <> ^id, data, 2_000)
    assert shown(data, "2026-03-02T10:25:00Z") == [[0.0, 0.0], [0.1, 10.0], [0.2, 20.0]]

    # the whole run came along: until the next one begins, not into it
    assert %{from: from, to: to, window: nil} = data.recorded
    assert {from, to} == {ms("2026-03-02T10:00:00Z"), ms("2026-03-02T11:00:00Z") - 1}
    assert [[0.5, 50.0] | _] = Enum.reverse(shown(data, "2026-03-02T10:59:59Z"))

    # two quick moves: the plot ends with the second, run 2 up to 11:35
    scrub(view, "2026-03-02T10:45:00Z")
    scrub(view, "2026-03-02T11:35:00Z")
    render_async(view, 2_000)

    assert_push_event(
      view,
      "xy-data-" <> ^id,
      %{series: [%{points: [[0.6, 60.0, _] | _]}]} = data,
      2_000
    )

    assert shown(data, "2026-03-02T11:35:00Z") ==
             [[0.6, 60.0], [0.7, 70.0], [0.8, 80.0], [0.9, 90.0]]

    # a time in the same run needs nothing from the server
    scrub(view, "2026-03-02T11:05:00Z")
    render_async(view, 2_000)
    data_event = "xy-data-" <> id
    %{proxy: {ref, _topic, _}} = view
    refute_receive {^ref, {:push_event, ^data_event, _}}

    # a recorded plot takes no live reports
    send(
      view.pid,
      {:plot_data, {{~c"127.0.0.1", 1}, node.uuid}, [{"xy_x", "value", [[1.0, %{t: 1.0}]]}]}
    )

    render(view)
    add = "xy-add-" <> id
    refute_receive {^ref, {:push_event, ^add, _}}
  end

  test "opened at an earlier time of the last run, it shows that time" do
    # the points are loaded for the end of the session first
    view = open(session(), at: "2026-03-02T11:05:00Z")
    id = Widgets.xy_plot_id(sys(view), "x", "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^id, %{recorded: %{at: at}}, 2_000)
    assert at == ms("2026-03-02T11:05:00Z")
  end

  test "a time without a clear run does not stand for the times before it" do
    node = session()
    match = :sys.get_state(open(node, %{}).pid).socket.assigns.match
    segment = Enum.find(match.modules["segment"].parameters, &(&1.name == "value"))
    # a second value at the time that run 2 begins
    insert_readings!(segment, [{3, at("2026-03-02T11:00:00Z")}])

    view = open(node, at: "2026-03-02T11:01:00Z")
    id = Widgets.xy_plot_id(sys(view), "x", "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    render_async(view, 2_000)

    # run 1 is whole before that
    scrub(view, "2026-03-02T10:59:00Z")
    from = ms("2026-03-02T10:00:00Z")
    assert_push_event(view, "xy-data-" <> ^id, %{recorded: %{from: ^from}} = data, 2_000)
    assert length(shown(data, "2026-03-02T10:59:00Z")) == 6
  end

  test "a run passed quickly gives few points, and all of them once the time stays" do
    # every load after the first counts as made in passing
    put_env(:xy_plot_passing_ms, 60_000)
    # run 2 has 1601 more pairs, one a second
    view = open(session(1_600), at: "2026-03-02T10:25:00Z")
    id = Widgets.xy_plot_id(sys(view), "x", "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    render_async(view, 2_000)
    assert_push_event(view, "xy-data-" <> ^id, %{keep: false}, 2_000)

    scrub(view, "2026-03-02T11:35:00Z")
    assert_push_event(view, "xy-data-" <> ^id, %{keep: false} = few, 2_000)
    assert length(shown(few, "2026-03-02T11:59:00Z")) in 750..1_500
    # the same run again, in the view the browser has by now
    assert_push_event(view, "xy-data-" <> ^id, %{keep: true} = data, 2_000)
    assert [[0.6, 60.0] | _] = shown(data, "2026-03-02T11:35:00Z")
    assert length(shown(data, "2026-03-02T11:59:00Z")) == 6 + 1_601

    # once
    data_event = "xy-data-" <> id
    %{proxy: {ref, _topic, _}} = view
    refute_receive {^ref, {:push_event, ^data_event, _}}, 500
  end

  test "a thinned run gives the last point before the time once it stays" do
    put_env(:xy_plot_max_points, 50)
    # run 2 has 1601 more pairs, one a second from 11:00:01.5
    view = open(session(1_600), at: "2026-03-02T11:10:00Z")
    id = Widgets.xy_plot_id(sys(view), "x", "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^id, %{recorded: %{origin: origin}} = data, 2_000)
    assert length(shown(data, "2026-03-02T11:59:00Z")) <= 50

    exact = fn iso ->
      at = ms(iso)
      assert_push_event(view, "xy-exact-" <> ^id, %{at: ^at, series: [%{k: 0} = s]}, 2_000)
      assert length(s.points) <= 50
      {hd(s.points), List.last(s.points), at - origin}
    end

    # the value at 11:10 itself
    assert {[0.6, 60.0, _], [0.7, 70.0, t], t} = exact.("2026-03-02T11:10:00Z")

    # two quick moves within the run: only the second, whose last pair is
    # 500 ms before it
    scrub(view, "2026-03-02T11:05:00Z")
    scrub(view, "2026-03-02T11:06:40Z")
    assert {[0.6, 60.0, _], [1.0, 1.0, last], t} = exact.("2026-03-02T11:06:40Z")
    assert t - last == 500

    # once for a time
    event = "xy-exact-" <> id
    %{proxy: {ref, _topic, _}} = view
    refute_receive {^ref, {:push_event, ^event, _}}, 500
  end

  test "a thinned window gives the last point before the time once it stays" do
    put_env(:xy_plot_max_points, 2)
    view = open(session(), at: "2026-03-02T11:25:00Z")
    id = Widgets.xy_plot_id(sys(view), {"setpoint", "target"}, "y")
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^id, _, 2_000)
    # no pair in this hour, though y was read
    at = ms("2026-03-02T11:25:00Z")
    assert_push_event(view, "xy-exact-" <> ^id, %{at: ^at, series: []}, 2_000)

    scrub(view, "2026-03-02T10:25:00Z")
    at = ms("2026-03-02T10:25:00Z")
    assert_push_event(view, "xy-exact-" <> ^id, %{at: ^at, series: [%{points: points}]}, 2_000)
    assert [[7.0, y, _]] = points
    assert y == 0
  end

  test "without a segment, the window ends at the chosen time" do
    view = open(session(), at: "2026-03-02T10:25:00Z")

    # 600 s before 10:25: only 10:20 (10:10 lies at the window's start, outside)
    log = Widgets.xy_plot_id(sys(view), "setpoint", "y")
    view |> with_target("#" <> log) |> render_hook("xy-ready", %{})
    render_async(view, 2_000)
    assert_push_event(view, "xy-data-" <> ^log, data, 2_000)
    assert shown(data, "2026-03-02T10:25:00Z") == [[2.0, 20.0]]

    # an hour before 10:25, as-of within 5 s: the target of 10:00 pairs
    # with y of 10:00 only
    asof = Widgets.xy_plot_id(sys(view), {"setpoint", "target"}, "y")
    view |> with_target("#" <> asof) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^asof, data, 2_000)
    assert shown(data, "2026-03-02T10:25:00Z") == [[7.0, 0.0]]
  end
end
