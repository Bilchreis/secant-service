defmodule SecantServiceWeb.SystemView.Runs do
  @moduledoc """
  The runs of a system spread over several nodes, worked out from when its
  sessions were recorded (`SecantService.DistributedSystems.recordings/1`),
  and the sessions that make it up at a time of a run.

  A run is a stretch in which the nodes were recorded without a pause of an
  hour or longer. It is not stored, and nothing refers to one but by a time.

  Times are Unix milliseconds. Everything here is pure.
  """

  alias SecantService.PlotDB.Gaps

  # a longer pause of all nodes ends a run
  @pause_ms :timer.hours(1)

  # The end of a recording is only known to the tracker's heartbeat (10 s),
  # and nodes that are switched off together end some seconds apart: for this
  # long after its end a node is not said to be off
  @end_slack_ms :timer.seconds(15)

  # what is narrower than this part of a track is not drawn
  @drawn 1000

  @typedoc "A recording with its `start` and `stop`."
  @type span :: map()

  @type run :: %{
          start: integer(),
          end: integer(),
          # by name, each with its spans, oldest first
          nodes: [{String.t(), [span()]}]
        }

  @typedoc """
  A session that may make up the system at a time. `rank` is 1 when it was
  recorded then and part of the system, 2 when it was recorded but became part
  of it later, 3 when it is the last one its node had before, and 4 when that
  one became part of it later. For the last two `since` has the sessions of
  other nodes that were part of the system after that one ended.
  """
  @type candidate :: %{
          uuid: String.t(),
          name: String.t(),
          address: String.t(),
          rank: 1..4,
          recorded?: boolean(),
          since: [%{uuid: String.t(), address: String.t()}]
        }

  @doc "The runs in `recordings`, oldest first, with `now` the end of open ones."
  @spec divide([map()], integer()) :: [run()]
  def divide(recordings, now) do
    recordings
    |> Enum.map(fn recording ->
      {start, stop} = Gaps.interval(recording, now)
      Map.merge(recording, %{start: start, stop: max(start, stop)})
    end)
    # of two that begin at once the longer one is last, and stays whole
    |> Enum.sort_by(&{&1.start, &1.stop})
    |> end_with_next()
    |> Enum.chunk_while(
      nil,
      fn
        span, nil ->
          {:cont, {span.stop, [span]}}

        span, {stop, spans} when span.start - stop >= @pause_ms ->
          {:cont, spans, {span.stop, [span]}}

        span, {stop, spans} ->
          {:cont, {max(stop, span.stop), [span | spans]}}
      end,
      fn
        nil -> {:cont, nil}
        {_stop, spans} -> {:cont, spans, nil}
      end
    )
    |> Enum.map(&run/1)
  end

  # Only one node can be at an address, but the recording of one that was
  # killed is taken to go on for a while: it ends when the next one begins.
  defp end_with_next(spans) do
    {spans, _next} =
      spans
      |> Enum.reverse()
      |> Enum.map_reduce(%{}, fn span, next ->
        stop = min(span.stop, Map.get(next, span.address, span.stop + 1) - 1)
        {%{span | stop: max(span.start, stop)}, Map.put(next, span.address, span.start)}
      end)

    Enum.reverse(spans)
  end

  # `spans` newest first
  defp run(spans) do
    %{
      start: List.last(spans).start,
      end: spans |> Enum.map(& &1.stop) |> Enum.max(),
      nodes: spans |> Enum.reverse() |> Enum.group_by(& &1.name) |> Enum.sort()
    }
  end

  @doc """
  The run that the time `t` belongs to: the last that began by then, else the
  first. Without a time the last. nil without runs.
  """
  @spec at([run()], integer() | nil) :: run() | nil
  def at([], _t), do: nil
  def at(runs, nil), do: List.last(runs)
  def at([first | _] = runs, t), do: runs |> Enum.filter(&(&1.start <= t)) |> List.last(first)

  @doc "The timeline of a run (`t:SecantServiceWeb.SystemView.History.range/0`): a gap is when no node was recorded."
  def range(run) do
    {gaps, _stop} =
      run.nodes
      |> Enum.flat_map(&elem(&1, 1))
      |> Enum.sort_by(& &1.start)
      |> Enum.reduce({[], run.start}, fn span, {gaps, stop} ->
        # one that follows at the same address begins a millisecond later
        gaps = if span.start > stop + 1, do: [[stop, span.start] | gaps], else: gaps
        {gaps, max(stop, span.stop)}
      end)

    %{start: run.start, end: run.end, gaps: Enum.reverse(gaps)}
  end

  @doc """
  The sessions that may make up the system at `t`, one per node that was
  recorded by then, those that count more first (`choose/2`), and the names of
  the nodes that were not recorded yet.
  """
  @spec candidates(run(), integer()) :: {[candidate()], [String.t()]}
  def candidates(run, t) do
    {found, later} =
      run.nodes
      |> Enum.map(fn {name, spans} -> {name, span_at(spans, t)} end)
      |> Enum.split_with(fn {_name, span} -> span != nil end)

    candidates =
      found
      |> Enum.map(fn {_name, span} -> {rank(span, t), span} end)
      |> Enum.sort_by(&order/1)
      |> Enum.map(fn {rank, span} ->
        span
        |> Map.take([:uuid, :name, :address])
        |> Map.merge(%{
          rank: rank,
          recorded?: rank < 3 or t - span.stop <= @end_slack_ms,
          since: if(rank < 3, do: [], else: since(run, span, t))
        })
      end)

    {candidates, Enum.map(later, &elem(&1, 0))}
  end

  defp since(run, off, t) do
    for {name, spans} <- run.nodes,
        name != off.name,
        span <- spans,
        span.start <= t and span.stop > off.stop,
        DateTime.to_unix(span.contributed_at, :millisecond) <= t,
        uniq: true,
        do: Map.take(span, [:uuid, :address])
  end

  # the one that covers `t`, the last begun of several, else the last ended
  defp span_at(spans, t) do
    begun = Enum.filter(spans, &(&1.start <= t))

    case Enum.filter(begun, &(&1.stop >= t)) do
      [] -> Enum.max_by(begun, & &1.stop, fn -> nil end)
      covering -> Enum.max_by(covering, & &1.start)
    end
  end

  defp rank(span, t) do
    case {span.stop >= t, DateTime.to_unix(span.contributed_at, :millisecond) <= t} do
      {true, true} -> 1
      {true, false} -> 2
      {false, true} -> 3
      {false, false} -> 4
    end
  end

  defp order({1, span}), do: {1, span.name}
  defp order({2, span}), do: {2, DateTime.to_unix(span.contributed_at, :microsecond)}
  defp order({rank, span}), do: {rank, -span.stop}

  @doc """
  The `candidates` that make up the system, without those whose place another
  one took. `roles` gives the role paths of a session (its uuid), or nil for
  one that is gone.

  Nodes that were recorded, and part of the system, all count, also when they
  contradict each other. Any other gives way to one before it that has its
  address or one of its roles. One that is off also gives way to those that had
  one of them since, whatever became of them, so that a node that was replaced
  does not come back when its replacement changes or is replaced itself.
  """
  @spec choose([candidate()], (String.t() -> [String.t()] | nil)) :: [candidate()]
  def choose(candidates, roles) do
    {chosen, _claimed} =
      Enum.reduce(candidates, {[], MapSet.new()}, fn candidate, {chosen, claimed} = acc ->
        claims = claims(candidate, roles.(candidate.uuid))

        cond do
          claims == nil ->
            acc

          candidate.rank == 1 or
              (MapSet.disjoint?(claims, claimed) and not replaced?(candidate, claims, roles)) ->
            {[candidate | chosen], MapSet.union(claimed, claims)}

          true ->
            acc
        end
      end)

    Enum.reverse(chosen)
  end

  defp replaced?(candidate, claims, roles) do
    Enum.any?(candidate.since, fn session ->
      later = claims(session, roles.(session.uuid))
      later != nil and not MapSet.disjoint?(claims, later)
    end)
  end

  @doc "The sessions (uuid) whose roles `choose/2` asks for."
  @spec asked([candidate()]) :: [String.t()]
  def asked(candidates),
    do:
      candidates
      |> Enum.flat_map(&[&1.uuid | Enum.map(&1.since, fn s -> s.uuid end)])
      |> Enum.uniq()

  defp claims(_session, nil), do: nil

  defp claims(session, roles),
    do: MapSet.new([{:address, session.address} | Enum.map(roles, &{:role, &1})])

  @doc """
  One lane per node over `{from, to}`: `%{name:, sessions: [%{uuid:, start:,
  stop:, later?:, pieces: [{start, stop}]}]}`, cut to that stretch. `later?`
  says that it is not the node's first session and begins there. Pauses within a session that are
  too narrow to be seen are left out.
  """
  def lanes(run, {from, to}) do
    narrow = div(to - from, @drawn)

    for {name, spans} <- run.nodes do
      sessions =
        spans
        |> Enum.group_by(& &1.uuid)
        |> Map.values()
        |> Enum.sort_by(&hd(&1).start)
        |> Enum.with_index()
        |> Enum.flat_map(fn {spans, index} ->
          spans |> pieces({from, to}, narrow) |> lane_session(hd(spans), index > 0, from)
        end)

      %{name: name, sessions: sessions}
    end
  end

  defp lane_session([], _first, _later?, _from), do: []

  defp lane_session([{start, _} | _] = pieces, first, later?, from) do
    {_, stop} = List.last(pieces)
    later? = later? and first.start >= from
    [%{uuid: first.uuid, start: start, stop: stop, later?: later?, pieces: pieces}]
  end

  defp pieces(spans, {from, to}, narrow) do
    spans
    |> Enum.filter(&(&1.stop >= from and &1.start <= to))
    |> Enum.reduce([], fn span, pieces ->
      {start, stop} = {max(span.start, from), min(span.stop, to)}

      case pieces do
        [{first, last} | rest] when start - last <= narrow -> [{first, max(last, stop)} | rest]
        _ -> [{start, stop} | pieces]
      end
    end)
    |> Enum.reverse()
  end

  @doc "`range` with the gaps that are wide enough to be seen in it."
  def drawn(%{start: start, end: stop} = range) do
    narrow = div(stop - start, @drawn)
    %{range | gaps: Enum.filter(range.gaps, fn [g0, g1] -> g1 - g0 > narrow end)}
  end
end
