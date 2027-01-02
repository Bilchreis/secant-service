defmodule SecantService.PlotDB.XYTest do
  @moduledoc """
  Aligned rows of several quantities (exact and as-of pairing, thinning,
  log-axis filter, member paths) and the runs of a state (segment start,
  change points, latest reading).
  """
  # not async: these readings create chunks of the readings hypertable,
  # which deadlocks with another async test creating chunks at the same time
  use SecantService.DataCase, async: false

  alias SecantService.PlotDB.XY
  alias SecantService.PlotDB.XY.Quantity
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage

  @t0 1_767_225_600_000_000
  @s 1_000_000

  defp param(datainfo), do: generate(parameter(datainfo: datainfo))

  defp double, do: param(%{"type" => "double"})

  # readings as {seconds after @t0, value}
  defp insert(parameter, readings) do
    rows =
      for {s, value} <- readings do
        Storage.to_row(value, parameter, DateTime.from_unix!(t(s), :microsecond), %{})
      end

    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)
  end

  defp t(s), do: @t0 + round(s * @s)

  defp q(parameter, path \\ nil, kind \\ :number) do
    {:ok, q} = Quantity.new(parameter, path, kind)
    q
  end

  defp span(opts \\ []), do: Keyword.merge([from: t(-1), to: t(1000)], opts)

  describe "quantities" do
    test "a number, a struct member, an array element; not a string or a struct" do
      struct =
        param(%{
          "type" => "struct",
          "members" => %{
            "field" => %{"type" => "double"},
            "name" => %{"type" => "string"},
            "pair" => %{
              "type" => "tuple",
              "members" => [%{"type" => "int"}, %{"type" => "double"}]
            }
          }
        })

      assert {:ok, %Quantity{column: :value_json, keys: ["field"]}} =
               Quantity.new(struct, "field", :number)

      assert {:ok, %Quantity{keys: ["pair", "1"]}} = Quantity.new(struct, "pair.f1", :number)
      assert :error = Quantity.new(struct, "name", :number)
      assert {:ok, %Quantity{kind: :state}} = Quantity.new(struct, "name", :state)
      assert :error = Quantity.new(struct, nil, :number)
      assert :error = Quantity.new(struct, "nothing", :number)

      array = param(%{"type" => "array", "members" => %{"type" => "double"}, "maxlen" => 4})

      assert {:ok, %Quantity{column: :value_float_array, keys: ["2"]}} =
               Quantity.new(array, "2", :number)

      assert :error = Quantity.new(array, nil, :number)
    end

    test "live values: a member by path, scaled, and nothing of the wrong kind" do
      struct =
        param(%{
          "type" => "struct",
          "members" => %{"field" => %{"type" => "scaled", "scale" => 0.5}}
        })

      assert Quantity.value(q(struct, "field"), %{field: 4}) == 2.0
      assert Quantity.value(q(struct, "field"), %{"field" => "x"}) == nil
      assert Quantity.value(q(double()), 3) == 3.0
      enum = param(%{"type" => "enum", "members" => %{"up" => 0, "down" => 1}})
      assert Quantity.value(q(enum, nil, :state), 1) == 1
    end
  end

  describe "exact pairing" do
    test "pairs only readings with equal timestamps, in time order" do
      x = double()
      y = double()
      insert(x, [{1, 0.1}, {2, 0.2}, {3, 0.3}, {4.5, 9.9}])
      insert(y, [{1, 10.0}, {2, 20.0}, {3, 30.0}, {4, 40.0}])

      assert XY.aligned([q(y), q(x)], span()) ==
               [[t(1), 10.0, 0.1], [t(2), 20.0, 0.2], [t(3), 30.0, 0.3]]
    end

    test "nothing pairs" do
      x = double()
      y = double()
      insert(x, [{1.5, 0.1}])
      insert(y, [{1, 10.0}])
      assert XY.aligned([q(y), q(x)], span()) == []
    end

    test "the span is (from, to]" do
      x = double()
      y = double()
      insert(x, [{1, 1.0}, {2, 2.0}, {3, 3.0}])
      insert(y, [{1, 1.0}, {2, 2.0}, {3, 3.0}])

      assert [[t2, _, _], [t3, _, _]] = XY.aligned([q(y), q(x)], from: t(1), to: t(3))
      assert {t2, t3} == {t(2), t(3)}
    end

    test "two members of one struct come from one reading" do
      loop =
        param(%{
          "type" => "struct",
          "members" => %{"field" => %{"type" => "double"}, "moment" => %{"type" => "double"}}
        })

      insert(loop, [
        {1, %{"field" => 0.1, "moment" => 2.0}},
        {2, %{"field" => 0.2, "moment" => 3.5}}
      ])

      assert XY.aligned([q(loop, "moment"), q(loop, "field")], span()) ==
               [[t(1), 2.0, 0.1], [t(2), 3.5, 0.2]]
    end

    test "an int x and a float y, and a scaled value" do
      x = param(%{"type" => "int"})
      y = param(%{"type" => "scaled", "scale" => 0.01})
      insert(x, [{1, 3}])
      insert(y, [{1, 250}])
      assert XY.aligned([q(y), q(x)], span()) == [[t(1), 2.5, 3.0]]
    end

    test "three quantities" do
      [a, b, c] = [double(), double(), double()]
      insert(a, [{1, 1.0}, {2, 2.0}])
      insert(b, [{1, 10.0}, {2, 20.0}])
      insert(c, [{2, 200.0}])
      assert XY.aligned([q(a), q(b), q(c)], span()) == [[t(2), 2.0, 20.0, 200.0]]
    end

    test "values at or below zero are left out on a log axis" do
      x = double()
      y = double()
      insert(x, [{1, 1.0}, {2, 2.0}, {3, 3.0}])
      insert(y, [{1, 1.0e-9}, {2, 1.0e-6}, {3, 0.0}])

      assert [[_, 1.0e-9, _], [_, 1.0e-6, _]] = XY.aligned([q(y), q(x)], span(positive: [0]))
    end

    test "many rows are thinned to at most max, keeping the first and the last" do
      x = double()
      y = double()
      readings = for i <- 1..1000, do: {i, i * 1.0}
      insert(x, readings)
      insert(y, readings)

      rows = XY.aligned([q(y), q(x)], span(max: 100))
      assert length(rows) <= 100
      assert length(rows) >= 90
      assert hd(rows) == [t(1), 1.0, 1.0]
      assert List.last(rows) == [t(1000), 1000.0, 1000.0]
    end
  end

  # a node can send any number, and the reading is stored as it was sent
  test "a number beyond float8's range is no value, and does not fail the query" do
    x = param(%{"type" => "struct", "members" => %{"f" => %{"type" => "double"}}})
    y = double()
    huge = Integer.pow(10, 400)
    insert(x, [{1, %{"f" => 0.1}}, {2, %{"f" => huge}}, {3, %{"f" => 0.3}}, {4, %{"f" => -huge}}])
    insert(y, [{1, 10.0}, {2, 20.0}, {3, 30.0}])

    assert XY.aligned([q(y), q(x, "f")], span()) == [[t(1), 10.0, 0.1], [t(3), 30.0, 0.3]]

    assert XY.aligned([q(y), q(x, "f")], span(pair: {:asof, 5_000})) ==
             [[t(1), 10.0, 0.1], [t(2), 20.0, 0.1], [t(3), 30.0, 0.3]]

    assert XY.latest(q(x, "f"), t(10)) == {t(3), 0.3}
  end

  test "more_than? counts the readings of the span" do
    x = double()
    insert(x, for(i <- 1..5, do: {i, 1.0}))
    assert XY.more_than?(q(x), t(1), t(5), 3)
    refute XY.more_than?(q(x), t(1), t(5), 4)
  end

  describe "as-of pairing" do
    test "each y with the latest x at or before it, within the tolerance" do
      temperature = double()
      resistance = double()
      insert(temperature, [{0, 10.0}, {3, 10.5}])
      insert(resistance, [{1, 120.0}, {4, 118.0}, {12, 110.0}])

      assert XY.aligned([q(resistance), q(temperature)], span(pair: {:asof, 5_000})) ==
               [[t(1), 120.0, 10.0], [t(4), 118.0, 10.5]]
    end

    test "a partner read before the span starts" do
      setpoint = double()
      y = double()
      insert(setpoint, [{0, 5.0}])
      insert(y, [{10, 1.0}])

      assert XY.aligned([q(y), q(setpoint)], from: t(5), to: t(20), pair: {:asof, 60_000}) ==
               [[t(10), 1.0, 5.0]]
    end

    test "thins the lead first, at most max rows" do
      x = double()
      y = double()
      insert(x, for(i <- 1..1000, do: {i, i * 1.0}))
      insert(y, for(i <- 1..1000, do: {i + 0.5, i * 2.0}))

      rows = XY.aligned([q(y), q(x)], span(max: 50, pair: {:asof, 1_000}, to: t(2000)))
      assert length(rows) <= 50
      assert hd(rows) == [t(1.5), 2.0, 1.0]
      assert List.last(rows) == [t(1000.5), 2000.0, 1000.0]
    end

    test "a member of the lead's own parameter reads the lead's reading; log filter on x" do
      loop =
        param(%{
          "type" => "struct",
          "members" => %{"a" => %{"type" => "double"}, "b" => %{"type" => "double"}}
        })

      x = double()
      insert(loop, [{1, %{"a" => 1.0, "b" => 2.0}}, {2, %{"a" => 3.0, "b" => 4.0}}])
      insert(x, [{0.5, -1.0}, {1.5, 7.0}])

      assert XY.aligned(
               [q(loop, "a"), q(loop, "b"), q(x)],
               span(pair: {:asof, 10_000}, positive: [2])
             ) ==
               [[t(2), 3.0, 4.0, 7.0]]
    end
  end

  describe "runs of a state" do
    setup do
      {:ok, sequence: param(%{"type" => "int"})}
    end

    test "the start of the latest run, ignoring repeats", %{sequence: s} do
      insert(s, [{1, 1}, {2, 1}, {5, 2}, {6, 2}, {9, 2}])
      assert XY.segment_start(q(s, nil, :state), t(10)) == {t(5), 2}
      assert XY.segment_end(q(s, nil, :state), 2, t(10)) == nil
      assert XY.segment_end(q(s, nil, :state), 1, t(4)) == t(5)
      # no reading yet
      assert XY.segment_end(q(s, nil, :state), nil, t(0)) == t(1)
      # in force at an earlier time
      assert XY.segment_start(q(s, nil, :state), t(4)) == {t(1), 1}
    end

    test "a run that began days ago", %{sequence: s} do
      day = 86_400
      insert(s, [{0, 1}, {day, 2}, {5 * day, 2}, {6 * day, 2}])
      assert XY.segment_start(q(s, nil, :state), t(6 * day)) == {t(day), 2}
      # nothing at all in the last days, and no run before
      assert XY.segment_start(q(s, nil, :state), t(day - 1)) == {t(0), 1}
      insert(s, [{7 * day, 3}])
      assert XY.segment_start(q(s, nil, :state), t(8 * day)) == {t(7 * day), 3}
      assert XY.segment_start(q(s, nil, :state), t(30 * day)) == {t(7 * day), 3}
    end

    test "two values at the time of the newest reading give no run", %{sequence: s} do
      insert(s, [{1, 1}, {2, 2}, {2, 3}])
      assert XY.segment_start(q(s, nil, :state), t(5)) == nil
    end

    test "nothing read up to then", %{sequence: s} do
      insert(s, [{5, 1}])
      assert XY.segment_start(q(s, nil, :state), t(4)) == nil
    end

    test "on a struct member" do
      p =
        param(%{
          "type" => "struct",
          "members" => %{"run" => %{"type" => "int"}, "x" => %{"type" => "double"}}
        })

      insert(p, [
        {1, %{"run" => 1, "x" => 0.0}},
        {2, %{"run" => 2, "x" => 1.0}},
        {3, %{"run" => 2, "x" => 2.0}}
      ])

      assert XY.segment_start(q(p, "run", :state), t(3)) == {t(2), 2}
    end

    test "change points: one per change, the span's first always", %{sequence: s} do
      insert(s, [{1, 0}, {2, 0}, {3, 1}, {4, 1}, {5, 1}, {6, 2}])
      assert XY.changes(q(s, nil, :state), t(1), t(10)) == [{t(2), 0}, {t(3), 1}, {t(6), 2}]
      assert XY.changes(q(s, nil, :state), t(10), t(20)) == []
    end

    test "the latest reading, of a state and of a number", %{sequence: s} do
      assert XY.latest(q(s, nil, :state), t(10)) == nil
      insert(s, [{1, 0}, {3, 1}])
      assert XY.latest(q(s, nil, :state), t(2)) == {t(1), 0}
      assert XY.latest(q(s), t(10)) == {t(3), 1.0}
    end

    test "the recent readings, oldest first, the latest of them" do
      d = double()
      insert(d, [{1, 1.0}, {2, 2.0}, {3, 3.0}, {4, 4.0}])
      assert XY.recent(q(d), t(2), t(4), 10) == [{t(2), 2.0}, {t(3), 3.0}, {t(4), 4.0}]
      assert XY.recent(q(d), t(1), t(3), 2) == [{t(2), 2.0}, {t(3), 3.0}]
      assert XY.recent(q(d), t(5), t(9), 10) == []
    end

    test "a double state is a float, as a live value is" do
      d = double()
      insert(d, [{1, 1.0}, {2, 2.0}, {3, 2.0}])
      assert XY.segment_start(q(d, nil, :state), t(5)) == {t(2), 2.0}
      assert XY.changes(q(d, nil, :state), t(0), t(5)) == [{t(1), 1.0}, {t(2), 2.0}]
      assert XY.latest(q(d, nil, :state), t(5)) == {t(3), 2.0}
      assert Quantity.value(q(d, nil, :state), 2.0) === 2.0
    end

    test "enum and string states" do
      enum = param(%{"type" => "enum", "members" => %{"up" => 0, "down" => 1}})
      insert(enum, [{1, 0}, {2, 1}])
      assert XY.changes(q(enum, nil, :state), t(0), t(5)) == [{t(1), 0}, {t(2), 1}]

      text = param(%{"type" => "string"})
      insert(text, [{1, "a"}, {2, "a"}, {3, "b"}])
      assert XY.segment_start(q(text, nil, :state), t(5)) == {t(3), "b"}
    end

    # a queue's current item is empty while the queue is idle
    test "an empty value starts no run" do
      item = param(%{"type" => "string"})
      insert(item, [{1, "a"}, {2, "a"}, {3, ""}, {4, "b"}, {5, ""}, {6, ""}])
      assert XY.segment_start(q(item, nil, :state), t(3)) == {t(1), "a"}
      assert XY.segment_start(q(item, nil, :state), t(6)) == {t(4), "b"}

      idle = param(%{"type" => "string"})
      insert(idle, [{1, ""}])
      assert XY.segment_start(q(idle, nil, :state), t(2)) == nil
    end
  end
end
