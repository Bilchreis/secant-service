defmodule SecantService.PlotDB.ActivityTest do
  @moduledoc "The activity states from status readings: the pure parts."
  use ExUnit.Case, async: true

  alias SecantService.PlotDB.Activity

  defp s(ms, code, text \\ ""), do: {ms, code, text}

  describe "intervals/2" do
    test "single-shot acquisitions" do
      events = [s(0, 100), s(10, 300), s(14, 100), s(70, 300), s(74, 100)]

      assert Activity.intervals(events) == [
               [0, 10, "idle", nil],
               [10, 14, "acq", nil],
               [14, 70, "idle", nil],
               [70, 74, "acq", nil],
               [74, nil, "idle", nil]
             ]
    end

    test "hold and continue" do
      events = [s(0, 100), s(10, 300), s(50, 150), s(70, 300), s(100, 100)]

      assert Activity.intervals(events) == [
               [0, 10, "idle", nil],
               [10, 50, "acq", nil],
               [50, 70, "held", nil],
               [70, 100, "acq", nil],
               [100, nil, "idle", nil]
             ]
    end

    test "prepare before go is idle" do
      assert Activity.intervals([s(0, 100), s(5, 340), s(9, 150)]) == [[0, nil, "idle", nil]]
    end

    test "a queue reload during a run stays acquiring" do
      assert Activity.intervals([s(0, 300), s(5, 340), s(9, 300)]) == [[0, nil, "acq", nil]]
    end

    test "an end in ERROR, of an acquisition and of a hold, keeps the end status" do
      assert [[0, 5, "acq", ["ERROR", "overload"]], [5, nil, "idle", nil]] =
               Activity.intervals([s(0, 300), s(5, 400, "overload")])

      assert [_, [5, 9, "held", ["ERROR", "interlock"]], _] =
               Activity.intervals([s(0, 300), s(5, 150), s(9, 400, "interlock")])
    end

    test "an unreadable code changes nothing" do
      assert Activity.intervals([s(0, 300), s(5, nil), s(9, "x")]) == [[0, nil, "acq", nil]]
    end

    test "a gap ends the entry without an end status, and nothing is known until the next reading" do
      events = [s(0, 300), {:gap, 5}, s(12, 100)]

      assert Activity.intervals(events) == [[0, 5, "acq", nil], [12, nil, "idle", nil]]
    end

    test "nothing before the first reading, and the state in force at the start keeps its true start" do
      assert Activity.intervals([s(10, 100)]) == [[10, nil, "idle", nil]]

      assert Activity.intervals([s(10, 100)], %{state: :acq, since: -50}) ==
               [[-50, 10, "acq", nil], [10, nil, "idle", nil]]
    end
  end

  describe "merge_runs/2" do
    test "acquisitions closer than the resolution become a run, with count and total" do
      entries = [
        [0, 10, "idle", nil],
        [10, 14, "acq", nil],
        [14, 16, "idle", nil],
        [16, 20, "acq", nil],
        [20, 30, "held", nil],
        [30, 31, "acq", nil],
        [31, 100, "idle", nil]
      ]

      assert Activity.merge_runs(entries, 5) == [
               [0, 10, "idle", nil],
               # 16–31 is one acquisition, held in between
               [10, 31, "run", [2, 4 + 4 + 10 + 1]],
               [31, 100, "idle", nil]
             ]
    end

    test "entries further apart, an acquisition with its holds, and an open entry stay as they are" do
      entries = [
        [10, 14, "acq", nil],
        [14, 50, "idle", nil],
        [50, 60, "acq", nil],
        [60, 61, "idle", nil],
        [61, nil, "acq", nil]
      ]

      assert Activity.merge_runs(entries, 5) == entries
    end

    test "a run of runs adds up, and an unknown count stays unknown" do
      runs = [[0, 10, "run", [3, 6]], [10, 11, "idle", nil], [11, 20, "run", [2, 4]]]
      assert Activity.merge_runs(runs, 5) == [[0, 20, "run", [5, 10]]]

      unknown = [[0, 10, "run", nil], [10, 11, "idle", nil], [11, 20, "run", [2, 4]]]
      assert Activity.merge_runs(unknown, 5) == [[0, 20, "run", nil]]
    end

    test "entries across a gap are not joined" do
      entries = [[0, 5, "acq", nil], [8, 9, "acq", nil]]
      assert Activity.merge_runs(entries, 100) == entries
    end
  end

  test "as_runs makes contiguous active stretches unknown runs" do
    entries = [[0, 5, "idle", nil], [5, 8, "acq", nil], [8, 9, "held", nil], [9, 20, "idle", nil]]

    assert Activity.as_runs(entries) == [
             [0, 5, "idle", nil],
             [5, 9, "run", nil],
             [9, 20, "idle", nil]
           ]
  end

  test "stop/2 and step/2 for live updates" do
    {state, nil} = Activity.step(Activity.unknown(), {10, 300, ""})
    assert state == %{state: :acq, since: 10}
    assert Activity.step(state, {12, 300, ""}) == {state, nil}
    assert {%{state: :unknown}, [10, 20, "acq", nil]} = Activity.stop(state, 20)
  end
end
