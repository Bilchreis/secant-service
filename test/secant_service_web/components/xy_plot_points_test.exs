defmodule SecantServiceWeb.Components.XYPlot.PointsTest do
  @moduledoc """
  The x–y plot's points without the component: what a load gives the
  chart, and live batches: exact pairs across batches, as-of pairs against
  the latest `x`, a segment change, series names and colours, log axes.
  """
  use ExUnit.Case, async: true

  alias SecantService.PlotDB.XY.Quantity
  alias SecantServiceWeb.Components.XYPlot
  alias SecantServiceWeb.Components.XYPlot.Points

  @t0 1_767_225_600.0

  defp quantity(datainfo, path \\ nil, kind \\ :number) do
    {:ok, q} =
      Quantity.new(%{id: System.unique_integer([:positive]), datainfo: datainfo}, path, kind)

    q
  end

  defp config(opts \\ []) do
    Map.merge(
      %{
        x: quantity(%{"type" => "double"}),
        y: quantity(%{"type" => "double"}),
        series: nil,
        segment: nil,
        series_name: nil,
        y_name: "current",
        pair: :exact,
        x_log: false,
        y_log: false
      },
      Map.new(opts)
    )
  end

  defp r(s, value), do: [value, %{t: @t0 + s}]
  defp us(s), do: trunc((@t0 + s) * 1_000_000)

  defp start(config, info \\ %{}) do
    {state, []} = Points.loaded(config, [], Map.merge(%{until: us(0)}, info))
    state
  end

  defp added(events),
    do: for({:add, series, _muted} <- events, s <- series, do: {s.name, s.points})

  describe "exact pairing" do
    test "pairs reports with equal times, also across batches" do
      config = config()
      state = start(config)

      {state, events} =
        Points.apply_batch(state, %{x: [r(1, 0.1), r(2, 0.2)], y: [r(1, 10.0)]}, config)

      assert added(events) == [{"current", [[0.1, 10.0]]}]

      # the y of the second x comes in the next batch
      {_state, events} = Points.apply_batch(state, %{y: [r(2, 20.0)]}, config)
      assert added(events) == [{"current", [[0.2, 20.0]]}]
    end

    test "reports the load covered are skipped" do
      config = config()
      state = start(config, %{until: us(5)})

      {_state, events} =
        Points.apply_batch(state, %{x: [r(4, 1.0), r(6, 2.0)], y: [r(4, 1.0), r(6, 3.0)]}, config)

      assert added(events) == [{"current", [[2.0, 3.0]]}]
    end

    # the writer stored y at 5 s, but still held its x when the plot loaded
    test "a stored reading without a partner waits for the writer's" do
      config = config()
      state = start(config, %{until: us(4), unmatched: %{x: [], y: [{us(5), 50.0}]}})

      {state, events} = Points.apply_batch(state, %{x: [[0.5, %{t_us: us(5)}]]}, config)
      assert added(events) == [{"current", [[0.5, 50.0]]}]

      # the y again (the writer still held it when the plot asked) is skipped
      {_state, events} = Points.apply_batch(state, %{y: [[50.0, %{t_us: us(5)}]]}, config)
      assert events == []
    end

    test "two members of one value pair in their own report" do
      loop = %{
        "type" => "struct",
        "members" => %{"field" => %{"type" => "double"}, "moment" => %{"type" => "double"}}
      }

      config = config(x: quantity(loop, "field"), y: quantity(loop, "moment"))
      reports = [r(1, %{field: 0.1, moment: 2.0}), r(2, %{field: 0.2, moment: 3.5})]
      {_state, events} = Points.apply_batch(start(config), %{x: reports, y: reports}, config)
      assert added(events) == [{"current", [[0.1, 2.0], [0.2, 3.5]]}]
    end

    test "a report with an impossible timestamp is left out" do
      config = config()

      {_state, events} =
        Points.apply_batch(
          start(config),
          %{x: [[0.3, %{t: 1.0e308}], r(1, 0.1)], y: [[30.0, %{t: 1.0e308}], r(1, 10.0)]},
          config
        )

      assert added(events) == [{"current", [[0.1, 10.0]]}]
    end

    test "log axes leave out values at or below zero" do
      config = config(y_log: true)
      batch = %{x: [r(1, 1.0), r(2, 2.0)], y: [r(1, 0.0), r(2, 1.0e-6)]}
      {_state, events} = Points.apply_batch(start(config), batch, config)
      assert added(events) == [{"current", [[2.0, 1.0e-6]]}]
    end
  end

  describe "readings not yet stored" do
    test "carry their time in microseconds" do
      config = config()
      batch = %{x: [[0.5, %{t_us: us(1)}]], y: [[5.0, %{t_us: us(1)}]]}
      {_state, events} = Points.apply_batch(start(config), batch, config)
      assert added(events) == [{"current", [[0.5, 5.0]]}]
    end

    # the page's batches carry them again: they were not yet published when
    # the load asked the writer
    test "are not drawn again when a batch brings them" do
      for pair <- [:exact, {:asof, 5000}] do
        config = config(pair: pair)
        stored = fn s, v -> [v, %{t_us: us(s)}] end

        pending = %{
          x: [stored.(1, 0.1), stored.(2, 0.2), stored.(3, 0.3)],
          y: [stored.(1, 1.0), stored.(2, 2.0)]
        }

        {state, events} = Points.apply_batch(start(config), pending, config)
        assert added(events) == [{"current", [[0.1, 1.0], [0.2, 2.0]]}]

        # x of 2 and 3 again; y of 3 is new, and pairs with the x it waited for
        batch = %{x: [r(2, 0.2), r(3, 0.3), r(4, 0.4)], y: [r(2, 2.0), r(3, 3.0), r(4, 4.0)]}
        {_state, events} = Points.apply_batch(state, batch, config)
        assert added(events) == [{"current", [[0.3, 3.0], [0.4, 4.0]]}], inspect(pair)
      end
    end
  end

  describe "a live window" do
    test "loads again once it has moved on by a tenth" do
      window = 600 * 1_000_000
      now = System.os_time(:microsecond)
      config = %{window_us: window}

      refute XYPlot.window_moved?(%Points{from: now - window}, config)
      assert XYPlot.window_moved?(%Points{from: now - window - div(window, 10) - 1}, config)
      # a segment holds the plot from its start
      refute XYPlot.window_moved?(%Points{from: 0, segment: {0, 1}}, config)
    end
  end

  describe "as-of pairing" do
    test "each y with the latest x within the tolerance; x seeded by the load" do
      config = config(pair: {:asof, 5_000})
      state = start(config, %{recent_x: [{us(-1), 10.0}]})

      batch = %{x: [r(3, 10.5)], y: [r(1, 120.0), r(4, 118.0), r(9, 100.0)]}
      {_state, events} = Points.apply_batch(state, batch, config)
      # the y at 9 s is 6 s after the latest x
      assert added(events) == [{"current", [[10.0, 120.0], [10.5, 118.0]]}]
    end

    test "a y that comes after a newer x pairs with the x read before it" do
      config = config(pair: {:asof, 5_000})
      state = start(config, %{recent_x: [{us(-1), 1.0}]})

      # x at 8 s came in an earlier batch than the y read at 4 s
      {state, []} = Points.apply_batch(state, %{x: [r(8, 8.0)]}, config)
      {state, events} = Points.apply_batch(state, %{y: [r(4, 4.0)]}, config)
      assert added(events) == [{"current", [[1.0, 4.0]]}]

      # and one read past the tolerance of every earlier x pairs with none
      {_state, events} = Points.apply_batch(state, %{y: [r(7, 7.0)]}, config)
      assert events == []
    end

    # the load gave the stored x up to 3 s; the writer still held the y
    test "the writer's y readings pair with the stored x before them" do
      config = config(pair: {:asof, 5_000})
      state = start(config, %{until: us(0), recent_x: [{us(1), 0.1}, {us(2), 0.2}, {us(3), 0.3}]})
      stored = fn s, v -> [v, %{t_us: us(s)}] end

      pending = %{
        x: [stored.(1, 0.1), stored.(2, 0.2), stored.(3, 0.3)],
        y: [stored.(1, 1.0), stored.(2, 2.0), stored.(2.5, 2.5), stored.(3, 3.0)]
      }

      {state, events} = Points.apply_batch(state, pending, config)
      assert added(events) == [{"current", [[0.1, 1.0], [0.2, 2.0], [0.2, 2.5], [0.3, 3.0]]}]
      assert Enum.map(state.recent_x, &elem(&1, 0)) == [us(1), us(2), us(3)]
    end

    test "an x at the same time as a y counts" do
      config = config(pair: {:asof, 1_000})

      {_state, events} =
        Points.apply_batch(start(config), %{x: [r(1, 1.0)], y: [r(1, 2.0)]}, config)

      assert added(events) == [{"current", [[1.0, 2.0]]}]
    end
  end

  describe "segments" do
    setup do
      {:ok, config: config(segment: quantity(%{"type" => "int"}, nil, :state))}
    end

    test "a change of value resets, and older points of the batch go", %{config: config} do
      state = start(config, %{segment: {us(-10), 2}})

      batch = %{
        segment: [r(1, 2), r(3, 3)],
        x: [r(2, 0.2), r(4, 0.4)],
        y: [r(2, 20.0), r(4, 40.0)]
      }

      {state, events} = Points.apply_batch(state, batch, config)
      assert [:reset, {:add, [%{points: [[0.4, 40.0]]}], []}] = events
      assert state.segment == {us(3), 3}
    end

    # nodebook stamps the run number with the batch's latest sample, which
    # the load may hold while the writer still holds the run number
    test "a change stamped at the newest loaded point resets", %{config: config} do
      state = start(config, %{until: us(5), segment: {us(-10), 1}})
      {state, [:reset]} = Points.apply_batch(state, %{segment: [r(5, 2)]}, config)
      assert state.segment == {us(5), 2}
    end

    test "a repeated value keeps the plot", %{config: config} do
      state = start(config, %{segment: {us(-10), 2}})
      {_state, events} = Points.apply_batch(state, %{segment: [r(1, 2)]}, config)
      assert events == []
    end

    test "an empty value keeps the plot, and the next value resets" do
      config = config(segment: quantity(%{"type" => "string"}, nil, :state))
      state = start(config, %{segment: {us(-10), "a"}})

      {state, []} = Points.apply_batch(state, %{segment: [r(1, ""), r(2, "a")]}, config)
      assert state.segment == {us(-10), "a"}

      {state, [:reset]} = Points.apply_batch(state, %{segment: [r(3, ""), r(4, "b")]}, config)
      assert state.segment == {us(4), "b"}
    end
  end

  describe "series" do
    test "names an enum by member and follows changes within a batch" do
      direction =
        quantity(%{"type" => "enum", "members" => %{"up" => 0, "down" => 1}}, nil, :state)

      config = config(series: direction, series_name: "sweep")
      state = start(config, %{series_value: 0})

      batch = %{series: [r(2, 1)], x: [r(1, 1.0), r(3, 3.0)], y: [r(1, 1.0), r(3, 3.0)]}
      {state, events} = Points.apply_batch(state, batch, config)
      assert added(events) == [{"sweep up", [[1.0, 1.0]]}, {"sweep down", [[3.0, 3.0]]}]
      assert state.series_value == 1
    end

    test "a series change at or before the newest loaded point applies to later points" do
      cycle = quantity(%{"type" => "int"}, nil, :state)
      config = config(series: cycle, series_name: "cycle")
      state = start(config, %{until: us(5), series_value: 1, series_since: us(-10)})

      batch = %{series: [r(4, 2)], x: [r(6, 6.0)], y: [r(6, 6.0)]}
      {_state, events} = Points.apply_batch(state, batch, config)
      assert added(events) == [{"cycle 2", [[6.0, 6.0]]}]
    end

    test "a point that comes after a newer change is in the series of its time" do
      cycle = quantity(%{"type" => "int"}, nil, :state)
      config = config(series: cycle, series_name: "cycle")
      state = start(config, %{series_value: 0, series_since: us(-10)})

      # the change at 10 s comes with the x of 8 s; the y of 8 s, from a
      # slower module, a batch later
      {state, []} = Points.apply_batch(state, %{series: [r(10, 1)], x: [r(8, 8.0)]}, config)
      {state, events} = Points.apply_batch(state, %{y: [r(8, 8.0)]}, config)
      assert added(events) == [{"cycle 0", [[8.0, 8.0]]}]
      assert state.series_value == 1

      {_state, events} = Points.apply_batch(state, %{x: [r(11, 11.0)], y: [r(11, 11.0)]}, config)
      assert added(events) == [{"cycle 1", [[11.0, 11.0]]}]
    end

    # a node may report its unchanged value at every poll
    test "repeated reports of one value do not push older changes out" do
      cycle = quantity(%{"type" => "int"}, nil, :state)
      config = config(series: cycle, series_name: "cycle")
      state = start(config, %{series_value: 1, series_since: us(-10)})

      reports = [r(10, 2) | for(i <- 1..150, do: r(10 + i / 10, 2))]
      {state, []} = Points.apply_batch(state, %{series: reports, x: [r(9, 9.0)]}, config)
      assert state.series_history == [{us(-10), 1}, {us(10), 2}]

      {_state, events} = Points.apply_batch(state, %{y: [r(9, 9.0)]}, config)
      assert added(events) == [{"cycle 1", [[9.0, 9.0]]}]
    end

    test "a reload keeps the key of a series whose points are not stored yet" do
      cycle = quantity(%{"type" => "int"}, nil, :state)
      config = config(series: cycle, series_name: "cycle")
      rows = for i <- 1..2, do: {us(i), i * 1.0, i * 1.0, i}
      {state, _series} = Points.loaded(config, rows, %{until: us(2), series_value: 2})

      batch = %{series: [r(3, 3)], x: [r(3, 3.0)], y: [r(3, 3.0)]}
      {previous, [{:add, [%{k: 2}], []}]} = Points.apply_batch(state, batch, config)

      # the reload's rows end before cycle 3; the writer still holds it
      info = %{until: us(2), series_history: [{us(1), 1}, {us(2), 2}, {us(3), 3}]}
      {state, _series} = Points.loaded(config, rows, info, previous)
      pending = %{x: [[3.0, %{t_us: us(3)}]], y: [[3.0, %{t_us: us(3)}]]}
      {_state, [{:add, [series], []}]} = Points.apply_batch(state, pending, config)
      assert %{k: 2, c: 2, name: "cycle 3"} = series
    end

    test "a reload of the same plot keeps the series' keys and colours" do
      cycle = quantity(%{"type" => "int"}, nil, :state)
      config = config(series: cycle, series_name: "cycle")
      rows = for i <- 0..2, do: {us(i), i * 1.0, i * 1.0, i}
      {previous, _series} = Points.loaded(config, rows, %{until: us(2)})

      # cycle 0 has left the window; cycle 3 is new
      rows = for i <- 1..3, do: {us(i), i * 1.0, i * 1.0, i}
      {state, series} = Points.loaded(config, rows, %{until: us(3)}, previous)

      assert Enum.map(series, &{&1.name, &1.k, &1.c}) == [
               {"cycle 1", 1, 1},
               {"cycle 2", 2, 2},
               {"cycle 3", 3, 3}
             ]

      refute Map.has_key?(state.ordinals, 0)

      # a new segment starts afresh
      {_state, series} =
        Points.loaded(config, rows, %{until: us(3), segment: {us(1), 7}}, previous)

      assert Enum.map(series, & &1.k) == [0, 1, 2]
    end

    test "series whose names read the same stay apart by key" do
      config = config(series: quantity(%{"type" => "double"}, nil, :state), series_name: "B")
      rows = [{us(1), 1.0, 1.0, 1.00000001}, {us(2), 2.0, 2.0, 1.00000002}]
      {_state, series} = Points.loaded(config, rows, %{until: us(2)})
      assert [%{k: 0, name: name}, %{k: 1, name: name}] = series
    end

    test "the latest 12 series have their own colours, older ones are muted" do
      cycle = quantity(%{"type" => "int"}, nil, :state)
      config = config(series: cycle, series_name: "cycle")
      rows = for i <- 0..29, do: {us(i), i * 1.0, i * 1.0, i}
      {state, series} = Points.loaded(config, rows, %{until: us(30)})

      assert length(series) == 30
      assert Enum.count(series, & &1.muted) == 18
      assert %{name: "cycle 29", c: 5, muted: false} = List.last(series)
      assert %{name: "cycle 17", muted: true} = Enum.at(series, 17)

      # a 31st cycle mutes cycle 18
      batch = %{series: [r(31, 30)], x: [r(32, 1.0)], y: [r(32, 1.0)]}

      {_state, [{:add, [%{k: 30, name: "cycle 30", c: 6, muted: false}], [18]}]} =
        Points.apply_batch(state, batch, config)
    end
  end
end
