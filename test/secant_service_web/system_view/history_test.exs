defmodule SecantServiceWeb.SystemView.HistoryTest do
  @moduledoc """
  The timeline of a historical system view: range and gaps from spans and
  readings, the chosen time, playback through recorded time, and stored
  readings as the view's values.
  """
  use ExUnit.Case, async: true

  alias SecantService.PlotDB.Gaps
  alias SecantServiceWeb.SystemView.History

  @h 3_600_000

  defp t(hour), do: DateTime.from_unix!(hour * @h, :millisecond)
  defp span(from, to), do: {t(from), t(to), t(to), :stopped}

  describe "Gaps.from_spans/2" do
    test "closed spans: the covered time and the gaps between them" do
      assert Gaps.from_spans([span(8, 12), span(13, 17)], 100 * @h) ==
               {{8 * @h, 17 * @h}, [[12 * @h, 13 * @h]]}
    end

    test "an open span ends now, a stale one at its alive_until" do
      open = {t(8), t(9), nil, nil}
      assert {{_, now}, []} = Gaps.from_spans([open], 9 * @h + 1_000)
      assert now == 9 * @h + 1_000

      assert {{_, stale_end}, []} = Gaps.from_spans([open], 20 * @h)
      assert stale_end == 9 * @h
    end

    test "no spans" do
      assert Gaps.from_spans([], 0) == {nil, []}
    end
  end

  describe "range" do
    test "a session with a gap" do
      range = History.range(Gaps.from_spans([span(8, 12), span(13, 17)], 0), 7 * @h, 16 * @h)
      assert range == %{start: 8 * @h, end: 17 * @h, gaps: [[12 * @h, 13 * @h]]}
    end

    test "an old time stamp does not move the start" do
      range = History.range(Gaps.from_spans([span(8, 12)], 0), 0, 11 * @h)
      assert range.start == 8 * @h
    end

    test "a reading after the recorded time extends it, as a gap the end is not in" do
      range = History.range(Gaps.from_spans([span(8, 12)], 0), 9 * @h, 12 * @h + 300_000)
      assert range.end == 12 * @h + 300_000
      assert range.gaps == [[12 * @h, 12 * @h + 300_000]]
      assert History.in_gap?(range.gaps, 12 * @h + 1)
      refute History.in_gap?(range.gaps, range.end)
      # playback skips it
      assert History.advance(11 * @h, 2 * @h, range.gaps) > range.end
    end

    test "without spans, the readings; with neither, nothing" do
      assert History.range({nil, []}, 1_000, 5_000) == %{start: 1_000, end: 5_000, gaps: []}
      assert History.range({nil, []}, nil, nil) == :nothing
    end

    test "a session still recording ends now" do
      open = {t(8), t(9), nil, nil}
      range = History.range(Gaps.from_spans([open], 9 * @h), 8 * @h, 8 * @h + 10)
      assert range.end == 9 * @h
    end
  end

  test "a requested time is clamped into the range and quantised" do
    range = %{start: 1_000, end: 5_000, gaps: []}
    assert History.clamp("1970-01-01T00:00:02.0005Z", range) == 2_000
    assert History.clamp(0, range) == 1_000
    assert History.clamp(9_999, range) == 5_000
    assert History.clamp("nonsense", range) == 5_000
    assert History.clamp(nil, range) == 5_000

    assert History.end_of_ms(2_000) ==
             DateTime.add(DateTime.from_unix!(2_000, :millisecond), 999, :microsecond)
  end

  describe "advance" do
    @gaps [[10, 20], [30, 35]]

    test "without gaps on the way it adds the amount" do
      assert History.advance(0, 5, @gaps) == 5
      assert History.advance(40, 5, @gaps) == 45
    end

    test "one gap is skipped" do
      assert History.advance(5, 10, @gaps) == 25
    end

    test "two gaps in one step" do
      assert History.advance(5, 20, @gaps) == 40
    end

    test "starting inside a gap starts at its end" do
      assert History.advance(12, 0, @gaps) == 20
      assert History.advance(12, 3, @gaps) == 23
    end

    test "landing on a gap's start continues after it, and never moves back" do
      assert History.advance(5, 5, @gaps) == 20
      assert History.advance(7, 0, @gaps) == 7
      assert History.advance(7, -3, @gaps) == 7
    end
  end

  describe "values" do
    @status_info %{
      "type" => "tuple",
      "members" => [
        %{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}},
        %{"type" => "string"}
      ]
    }

    defp reading(id, column, value),
      do:
        Map.merge(
          %SecantService.SecNodes.Reading{
            parameter_id: id,
            timestamp: ~U[2026-03-02 10:00:00.250000Z]
          },
          %{column => value}
        )

    test "stored readings become processed values, a status with its colour" do
      status = %{id: 1, name: "status", datainfo: @status_info}
      value = %{id: 2, name: "value", datainfo: %{"type" => "double"}}

      readings = %{
        1 => reading(1, :value_json, %{"value" => [300, "ramping"]}),
        2 => reading(2, :value_float, 1.5)
      }

      values =
        History.values(readings, [{"current", status}, {"current", value}, {"voltage", value}])

      assert %{stat_color: :busy, stat_string: "ramping"} = values[{"current", "status"}]
      assert %{data_report: [1.5, %{t: t}]} = values[{"current", "value"}]
      assert_in_delta t, DateTime.to_unix(~U[2026-03-02 10:00:00Z]) + 0.25, 1.0e-6
      assert values[{"voltage", "value"}] == values[{"current", "value"}]
    end

    test "carry the qualifiers recorded with them, and the reading's time as t" do
      value = %{id: 2, name: "value", datainfo: %{"type" => "double"}}
      stored = %{reading(2, :value_float, 1.5) | qualifiers: %{"e" => 0.01, "_source" => "pt100"}}

      assert %{data_report: [1.5, qualifiers]} = report = History.processed(stored, value)
      t = DateTime.to_unix(~U[2026-03-02 10:00:00Z]) + 0.25
      assert qualifiers == %{:t => t, "e" => 0.01, "_source" => "pt100"}

      assert %{e: 0.01, qualifiers: %{"_source" => "pt100"}} =
               SecantServiceWeb.ValueFreshness.extract(report)
    end

    test "a stored status that is not [code, text] reads as unknown, like a live one" do
      status = %{id: 1, name: "status", datainfo: @status_info}
      readings = %{1 => reading(1, :value_json, %{"value" => "garbage"})}

      assert %{stat_code: :unknown, stat_color: :unknown, data_report: ["garbage", _]} =
               History.values(readings, [{"current", status}])[{"current", "status"}]
    end
  end
end
