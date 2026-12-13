defmodule SecantServiceWeb.SessionIntervalTest do
  @moduledoc """
  The interval of a recorded session: read from the address, kept inside the
  session, written back, and the session's range cut to it.
  """
  use ExUnit.Case, async: true

  alias SecantServiceWeb.SessionInterval

  @m 60_000
  @h 60 * @m

  # a session 08:00-17:00 (Unix ms from the epoch's day) with a gap 12-13
  @range %{start: 8 * @h, end: 17 * @h, gaps: [[12 * @h, 13 * @h]]}

  defp iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()
  defp params(from, to), do: %{"from" => iso(from), "to" => iso(to)}

  describe "parse/2" do
    test "an interval inside the session" do
      assert SessionInterval.parse(params(9 * @h, 10 * @h), @range) == {9 * @h, 10 * @h}
    end

    test "ends outside the session are clamped to its start and end" do
      assert SessionInterval.parse(params(7 * @h, 10 * @h), @range) == {8 * @h, 10 * @h}
      assert SessionInterval.parse(params(9 * @h, 18 * @h), @range) == {9 * @h, 17 * @h}
    end

    test "nothing, one end only, or unreadable text is the whole session" do
      assert SessionInterval.parse(%{}, @range) == nil
      assert SessionInterval.parse(%{"from" => iso(9 * @h)}, @range) == nil
      assert SessionInterval.parse(%{"to" => iso(9 * @h)}, @range) == nil
      assert SessionInterval.parse(%{"from" => "soon", "to" => iso(9 * @h)}, @range) == nil
      assert SessionInterval.parse(%{"from" => ["x"], "to" => iso(9 * @h)}, @range) == nil
    end

    test "a from not before the to is the whole session" do
      assert SessionInterval.parse(params(10 * @h, 10 * @h), @range) == nil
      assert SessionInterval.parse(params(11 * @h, 10 * @h), @range) == nil
    end

    test "an interval left empty by clamping is the whole session" do
      assert SessionInterval.parse(params(18 * @h, 19 * @h), @range) == nil
      assert SessionInterval.parse(params(5 * @h, 6 * @h), @range) == nil
    end

    test "an interval covering the whole session is the whole session" do
      assert SessionInterval.parse(params(8 * @h, 17 * @h), @range) == nil
      assert SessionInterval.parse(params(6 * @h, 20 * @h), @range) == nil
    end

    test "milliseconds and offsets are read" do
      p = %{"from" => "1970-01-01T10:00:00.250+01:00", "to" => "1970-01-01T10:00:00.750Z"}
      assert SessionInterval.parse(p, @range) == {9 * @h + 250, 10 * @h + 750}
    end
  end

  describe "query/1" do
    test "the whole session leaves the address alone" do
      assert SessionInterval.query(nil) == []
    end

    test "an interval reads back as itself" do
      q = SessionInterval.query({9 * @h + 5, 10 * @h})
      assert q == [from: iso(9 * @h + 5), to: iso(10 * @h)]

      assert SessionInterval.parse(Map.new(q, fn {k, v} -> {to_string(k), v} end), @range) ==
               {9 * @h + 5, 10 * @h}
    end
  end

  describe "bounds/2 and member?/2" do
    test "the interval, or the whole range" do
      assert SessionInterval.bounds(nil, @range) == {8 * @h, 17 * @h}
      assert SessionInterval.bounds({9 * @h, 10 * @h}, @range) == {9 * @h, 10 * @h}
      assert SessionInterval.member?(nil, 0)
      assert SessionInterval.member?({9 * @h, 10 * @h}, 10 * @h)
      refute SessionInterval.member?({9 * @h, 10 * @h}, 10 * @h + 1)
    end
  end

  describe "clip/2" do
    test "the whole session is the range itself" do
      assert SessionInterval.clip(@range, nil) == @range
    end

    test "a gap is cut at the interval's edges" do
      assert SessionInterval.clip(@range, {11 * @h + 30 * @m, 12 * @h + 30 * @m}) ==
               %{
                 start: 11 * @h + 30 * @m,
                 end: 12 * @h + 30 * @m,
                 gaps: [[12 * @h, 12 * @h + 30 * @m]]
               }

      assert SessionInterval.clip(@range, {12 * @h + 30 * @m, 14 * @h}) ==
               %{start: 12 * @h + 30 * @m, end: 14 * @h, gaps: [[12 * @h + 30 * @m, 13 * @h]]}
    end

    test "gaps outside the interval are dropped, also one touching it" do
      assert SessionInterval.clip(@range, {9 * @h, 10 * @h}).gaps == []
      assert SessionInterval.clip(@range, {13 * @h, 14 * @h}).gaps == []
    end
  end
end
