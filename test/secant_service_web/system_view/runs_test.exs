defmodule SecantServiceWeb.SystemView.RunsTest do
  @moduledoc "Runs of a system spread over several nodes, and its sessions at a time."
  use ExUnit.Case, async: true

  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Runs

  @day ~U[2026-12-22 00:00:00.000000Z]

  # `"18:20"`, or `{1, "18:20"}` a day later
  defp at({days, time}), do: @day |> DateTime.add(days, :day) |> put_time(time)
  defp at(time), do: put_time(@day, time)

  defp put_time(day, time) do
    seconds =
      time
      |> String.split(":")
      |> Enum.zip_with([3600, 60, 1], &(String.to_integer(&1) * &2))
      |> Enum.sum()

    DateTime.add(day, seconds, :second)
  end

  defp ms(time), do: time |> at() |> DateTime.to_unix(:millisecond)

  # a recording of `session` of `node`; `to` nil: still open, last alive `alive`
  defp span(node, session, from, to, opts \\ []) do
    %{
      uuid: session,
      name: node,
      address: Keyword.get(opts, :address, node <> ":1"),
      contributed_at: at(Keyword.get(opts, :contributed, from)),
      started_at: at(from),
      alive_until: at(to || Keyword.fetch!(opts, :alive)),
      ended_at: to && at(to)
    }
  end

  defp divide(spans, now \\ {9, "00:00"}), do: spans |> Enum.shuffle() |> Runs.divide(ms(now))
  defp bounds(runs), do: Enum.map(runs, &{&1.start, &1.end})

  # the sessions shown at `t`: `{uuid, recorded?}`, sorted, and the names of
  # the nodes that come later
  defp shown(spans, t, roles \\ %{}) do
    [run] = divide(spans)
    {candidates, later} = Runs.candidates(run, ms(t))
    chosen = Runs.choose(candidates, &Map.get(roles, &1, []))
    {chosen |> Enum.map(&{&1.uuid, &1.recorded?}) |> Enum.sort(), later}
  end

  describe "divide/2" do
    test "a node that restarts, and a restart of the service, stay in one run" do
      spans = [
        span("a", "a1", "18:00", "18:31"),
        span("p", "p1", "18:00", "18:20"),
        span("p", "p2", "18:25", "18:31"),
        span("a", "a2", "18:31:05", "19:00"),
        span("p", "p3", "18:31:07", "19:00")
      ]

      assert [run] = divide(spans)
      assert {run.start, run.end} == {ms("18:00"), ms("19:00")}
      assert Enum.map(run.nodes, &elem(&1, 0)) == ["a", "p"]
      assert Runs.range(run).gaps == [[ms("18:31"), ms("18:31:05")]]
    end

    test "a pause of an hour begins a new run, a shorter one does not" do
      assert [_, _] = divide([span("a", "1", "18:00", "19:00"), span("a", "2", "20:00", "21:00")])

      assert [_] =
               divide([span("a", "1", "18:00", "19:00"), span("a", "2", "19:59:59", "21:00")])
    end

    test "the pause counts from the last node to stop, not the last to start" do
      spans = [
        span("a", "a1", "18:00", "22:00"),
        span("p", "p1", "18:10", "18:20"),
        span("p", "p2", "22:30", "23:00")
      ]

      assert [_] = divide(spans)
    end

    test "an open recording goes on until now, a stale one ended when last alive" do
      spans = [
        span("a", "a1", "18:00", nil, alive: "18:59:50"),
        span("p", "p1", "18:00", nil, alive: "18:05")
      ]

      assert [run] = divide(spans, "19:00")
      assert run.end == ms("19:00")
      assert [run] = divide(tl(spans), "19:00")
      assert run.end == ms("18:05")
    end

    test "one session can be in two runs" do
      spans = [span("a", "a1", "18:00", "19:00"), span("a", "a1", {1, "18:00"}, {1, "19:00"})]

      assert bounds(divide(spans)) ==
               [{ms("18:00"), ms("19:00")}, {ms({1, "18:00"}), ms({1, "19:00"})}]
    end

    test "of two recordings that begin at once, the longer one stays whole" do
      spans = [span("a", "a1", "18:00", "18:00"), span("a", "a1", "18:00", "20:00")]

      for spans <- [spans, Enum.reverse(spans)] do
        assert bounds(Runs.divide(spans, ms({9, "00:00"}))) == [{ms("18:00"), ms("20:00")}]
      end
    end

    test "no recordings, no runs" do
      assert divide([]) == []
      assert Runs.at([], 5) == nil
    end
  end

  test "at/2: the last run begun by then, else the first; without a time the last" do
    runs = divide([span("a", "1", "18:00", "19:00"), span("a", "2", {1, "18:00"}, {1, "19:00"})])
    [tuesday, wednesday] = runs

    assert Runs.at(runs, ms("18:10")) == tuesday
    assert Runs.at(runs, ms({1, "03:00"})) == tuesday
    assert Runs.at(runs, ms({1, "18:00"})) == wednesday
    assert Runs.at(runs, ms("10:00")) == tuesday
    assert Runs.at(runs, nil) == wednesday
  end

  test "range/1: a gap is when no node was recorded, and playback jumps only that" do
    [run] =
      divide([
        span("a", "a1", "18:00", "18:40"),
        span("p", "p1", "18:00", "18:20"),
        span("p", "p1", "18:25", "18:35"),
        span("a", "a1", "18:50", "19:00")
      ])

    range = Runs.range(run)
    assert range == %{start: ms("18:00"), end: ms("19:00"), gaps: [[ms("18:40"), ms("18:50")]]}
    minute = 60_000
    assert History.advance(ms("18:19"), 2 * minute, range.gaps) == ms("18:21")
    assert History.advance(ms("18:39"), 2 * minute, range.gaps) == ms("18:51")
  end

  describe "the sessions at a time" do
    test "before, while a node is off, and after it came back changed" do
      spans = [
        span("a", "a1", "18:00", "19:00"),
        span("p", "p1", "18:00", "18:20"),
        span("p", "p2", "18:25", "19:00")
      ]

      assert shown(spans, "18:10") == {[{"a1", true}, {"p1", true}], []}
      assert shown(spans, "18:22") == {[{"a1", true}, {"p1", false}], []}
      assert shown(spans, "18:30") == {[{"a1", true}, {"p2", true}], []}
    end

    test "a node that was first recorded later is not there yet" do
      spans = [span("a", "a1", "18:00", "19:00"), span("g", "g1", "18:30", "19:00")]
      assert shown(spans, "18:10") == {[{"a1", true}], ["g"]}
    end

    test "nodes switched off together are not said to be off at the end" do
      spans = [span("a", "a1", "18:00", "19:00:10"), span("p", "p1", "18:00", "19:00")]
      assert shown(spans, "19:00:10") == {[{"a1", true}, {"p1", true}], []}
      longer = [span("a", "a1", "18:00", "19:00:20"), span("p", "p1", "18:00", "19:00")]
      assert shown(longer, "19:00:20") == {[{"a1", true}, {"p1", false}], []}
    end

    test "a node that came back at another address is shown from there" do
      spans = [
        span("p", "p1", "18:00", "18:20"),
        span("p", "p2", "18:25", "19:00", address: "p:2")
      ]

      roles = %{"p1" => ["x"], "p2" => ["x"]}
      assert shown(spans, "18:10", roles) == {[{"p1", true}], []}
      assert shown(spans, "18:22", roles) == {[{"p1", false}], []}
      assert shown(spans, "18:30", roles) == {[{"p2", true}], []}
    end
  end

  describe "nodes that took each other's place" do
    test "a replaced node goes when the new one begins" do
      spans = [span("old", "o", "18:00", "18:20"), span("new", "n", "18:30", "19:00")]
      roles = %{"o" => ["pressure"], "n" => ["pressure"]}

      assert {[{"o", false}], ["new"]} = shown(spans, "18:25", roles)
      assert {[{"n", true}], []} = shown(spans, "18:30", roles)
      # and does not come back when the new one is off as well
      longer = [span("t", "t", "18:00", "19:30") | spans]
      assert {[{"n", false}, {"t", true}], []} = shown(longer, "19:20", roles)
    end

    test "one that was replaced twice does not come back" do
      spans = [
        span("a", "a", "18:00", "18:10"),
        span("b", "b", "18:12", "18:20"),
        span("c", "c", "18:22", "19:00")
      ]

      roles = %{"a" => ["x"], "b" => ["x", "y"], "c" => ["y"]}
      assert {[{"c", true}], []} = shown(spans, "18:30", roles)
    end

    test "nor when its replacement came back with less, or is off" do
      spans = [
        span("t", "t", "18:00", "19:30"),
        span("a", "a", "18:00", "18:10"),
        span("b", "b1", "18:12", "18:20"),
        span("b", "b2", "18:22", "19:00")
      ]

      roles = %{"a" => ["x"], "b1" => ["x", "y"], "b2" => ["y"]}
      assert {[{"a", false}, {"t", true}], ["b"]} = shown(spans, "18:11", roles)
      assert {[{"b1", true}, {"t", true}], []} = shown(spans, "18:15", roles)
      assert {[{"b2", true}, {"t", true}], []} = shown(spans, "18:30", roles)
      assert {[{"b2", false}, {"t", true}], []} = shown(spans, "19:20", roles)
    end

    test "nor when its replacement moved to another address" do
      spans = [
        span("a", "a", "18:00", "18:10", address: "h:1"),
        span("b", "b1", "18:12", "18:20", address: "h:1"),
        span("b", "b2", "18:22", "19:00", address: "h:2")
      ]

      roles = %{"a" => ["x"], "b1" => ["y"], "b2" => ["y"]}
      assert {[{"b2", true}], []} = shown(spans, "18:30", roles)
    end

    test "nor while its replacement, killed, still counts as recorded" do
      spans = [
        span("a", "a", "18:00", "18:05"),
        span("b", "b", "18:10", "18:20:45", address: "h:1"),
        span("c", "c", "18:20", "19:00", address: "h:1")
      ]

      roles = %{"a" => ["x"], "b" => ["x", "y"], "c" => ["y"]}
      for t <- ["18:20:30", "18:20:50"], do: assert({[{"c", true}], []} = shown(spans, t, roles))
    end

    test "nor when its replacement ended while its own recording seemed to go on" do
      spans = [
        span("t", "t", "18:00", nil, alive: "18:01:25"),
        span("a", "a", "18:00", nil, alive: "18:01:00", address: "h:1"),
        span("b", "b", "18:01:10", "18:01:20", address: "h:1")
      ]

      [run] = divide(spans, "18:01:25")
      # and nothing was unrecorded in between
      assert Runs.range(run).gaps == []

      for t <- ["18:01:10", "18:01:15", "18:01:25"] do
        {candidates, _} = Runs.candidates(run, ms(t))
        chosen = Runs.choose(candidates, fn _ -> [] end)
        assert chosen |> Enum.map(& &1.uuid) |> Enum.sort() == ["b", "t"], t
      end
    end

    test "but one that was kept out takes nobody's place when it is off either" do
      spans = [
        span("a", "a", "18:00", "18:10"),
        span("c", "c", "18:00", "18:30"),
        span("b", "b", "18:05", "18:15", contributed: "18:40"),
        span("b", "b", "18:40", "19:00", contributed: "18:40")
      ]

      both = %{"a" => ["x"], "c" => ["y"], "b" => ["x", "y"]}
      assert {[{"a", false}, {"c", true}], []} = shown(spans, "18:11", both)

      for roles <- [both, %{both | "b" => ["x"]}],
          t <- ["18:15:20", "18:25"],
          do: assert({[{"a", false}, {"c", true}], []} = shown(spans, t, roles))
    end

    test "but one that itself came back after its replacement keeps its place when off" do
      spans = [
        span("t", "t", "18:00", "19:30"),
        span("a", "a1", "18:00", "18:10"),
        span("b", "b", "18:12", "18:20"),
        span("a", "a2", "18:22", "19:00")
      ]

      roles = %{"a1" => ["x"], "b" => ["x"], "a2" => ["x"]}
      assert {[{"a2", false}, {"t", true}], []} = shown(spans, "19:20", roles)
    end

    test "a copy that was accepted later gives way to the one that belonged" do
      spans = [
        span("a", "a", "18:00", "18:30"),
        span("c", "c", "18:00", "19:00", contributed: "18:31")
      ]

      roles = %{"a" => ["x"], "c" => ["x"]}
      assert {[{"a", true}], []} = shown(spans, "18:10", roles)
      # between the two it is recorded, and nobody else provides the role
      assert {[{"c", true}], []} = shown(spans, "18:30:30", roles)
      assert {[{"c", true}], []} = shown(spans, "18:40", roles)
    end

    test "one that joins later is shown at once when it takes nobody's place" do
      spans = [
        span("a", "a", "18:00", "19:00"),
        span("c", "c", "18:00", "19:00", contributed: "18:01")
      ]

      assert {[{"a", true}, {"c", true}], []} =
               shown(spans, "18:00:10", %{"a" => ["x"], "c" => ["y"]})
    end

    test "two that both belonged are both kept, for the page to say so" do
      spans = [span("a", "a", "18:00", "19:00"), span("b", "b", "18:00", "19:00")]
      roles = %{"a" => ["x"], "b" => ["x"]}
      assert {[{"a", true}, {"b", true}], []} = shown(spans, "18:10", roles)
    end

    test "of two at one address only the last to start counts" do
      spans = [
        span("old", "o", "18:00", "18:21", address: "h:1"),
        span("new", "n", "18:20", "19:00", address: "h:1")
      ]

      assert {[{"n", true}], []} = shown(spans, "18:20:30")
      assert {[{"n", true}], []} = shown(spans, "18:30")
    end

    test "a session that is gone leaves its place" do
      [run] = divide([span("a", "a", "18:00", "19:00"), span("b", "b", "18:00", "19:00")])
      {candidates, []} = Runs.candidates(run, ms("18:10"))
      assert [%{uuid: "b"}] = Runs.choose(candidates, &if(&1 == "a", do: nil, else: ["x"]))
    end
  end

  describe "lanes/2" do
    test "one per node, with its sessions, cut to the interval" do
      [run] =
        divide([
          span("a", "a1", "18:00", "19:00"),
          span("p", "p1", "18:00", "18:20"),
          span("p", "p2", "18:25", "19:00", address: "p:2")
        ])

      assert [%{name: "a", sessions: [a]}, %{name: "p", sessions: [p1, p2]}] =
               Runs.lanes(run, {ms("18:00"), ms("19:00")})

      assert a.pieces == [{ms("18:00"), ms("19:00")}]
      assert {a.later?, p1.later?, p2.later?} == {false, false, true}
      assert p2.pieces == [{ms("18:25"), ms("19:00")}]

      assert [_, %{sessions: [%{uuid: "p2", later?: false, start: start}]}] =
               Runs.lanes(run, {ms("18:30"), ms("18:40")})

      assert start == ms("18:30")
    end

    test "a new session after seconds is marked in a run of weeks" do
      spans = [
        span("p", "p1", "00:00", {10, "00:00"}),
        span("p", "p2", {10, "00:00:05"}, {21, "00:00"})
      ]

      [run] = divide(spans, {30, "00:00"})
      assert [%{sessions: [_, %{later?: true}]}] = Runs.lanes(run, {run.start, run.end})
    end

    test "nodes that dropped out together 30 000 times: few pieces, all when close" do
      minute = 60_000
      start = ms("00:00")

      nodes =
        for name <- ["a", "b"] do
          {name,
           for i <- 0..29_999 do
             from = start + i * minute
             %{uuid: name, name: name, start: from, stop: from + 50_000}
           end}
        end

      run = %{start: start, end: start + 30_000 * minute, nodes: nodes}
      range = Runs.range(run)
      assert length(range.gaps) == 29_999
      assert length(Runs.drawn(range).gaps) <= 1_000

      for lane <- Runs.lanes(run, {run.start, run.end}) do
        assert [%{pieces: pieces}] = lane.sessions
        assert length(pieces) <= 1_001
      end

      close = {start, start + 10 * minute}
      assert [%{sessions: [%{pieces: pieces}]}, _] = Runs.lanes(run, close)
      assert length(pieces) == 11

      # wide pauses in a stretch that shows them are bounded too
      wide = {start, start + 1_000 * minute}
      assert [%{sessions: [%{pieces: pieces}]}, _] = Runs.lanes(run, wide)
      assert length(pieces) <= 1_001
    end
  end
end
