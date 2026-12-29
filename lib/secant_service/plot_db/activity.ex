defmodule SecantService.PlotDB.Activity do
  @moduledoc """
  When an AcquisitionController was acquiring, held or idle, for the activity
  strip of its channels' plots (`assets/js/charts/activity.mjs`).

  The states come from the controller's recorded `status` readings, by the
  rules the acquisition recorder opens and ends cycles with
  (`SecantService.AcquisitionRecorder`):

    * BUSY outside Preparing (300–339, 350–399) starts an acquisition;
    * a Prepared code (x50–x59 of IDLE, WARN, ERROR) inside one holds it,
      and BUSY continues it;
    * Preparing (340–349) inside one keeps it going;
    * any other code ends it. Outside an acquisition, every code is idle.

  ## Entries

  A plot gets them as `[t0, t1, state, extra]` (Unix ms), in time order,
  tiling the known time:

    * `state` is `"acq"`, `"held"`, `"idle"` or `"run"`;
    * `t1` is nil only when the state lasts to the end of the recorded data
      (ongoing);
    * `extra` of an ended `"acq"` or `"held"` is `[code, text]` when the
      status that ended it is not IDLE (1xx), else nil;
    * `extra` of a `"run"` (acquisitions too close together to draw apart,
      see `merge_runs/2`) is `[count, total_ms]`, or nil where they are not
      known.

  Time in a recording gap (`SecantService.PlotDB.Gaps`), and before the
  session's first status reading, is unknown and has no entry: an entry a
  gap starts in ends there, without an end status.

  Entries cut by a window's edges keep their true start and end, found by
  searching the readings before and after the window (`last_before/4`,
  `first_after/4`), each search bounded by recording gaps and, past the
  current hour, done on the hourly status aggregates.

  ## Reading a window

  At most about #{1000} entries come back per window: entries closer than
  `window / 1000` are merged into runs. A window up to 12 h reads the status
  transitions from the raw readings; a longer one reads the per-bucket
  status codes of `reading_member_states` (`PlotDB.Aggregates.states/4`),
  carrying the state through buckets without readings, and its runs take
  their count and total from the recorded cycles, when the controller has
  any (`cycles?`).

  ## What the plots are sent

  `put/3` sets `option._activity = %{entries, aggregated, controller}` on the
  first load of a covered plot (number lines, heatmaps, Lines mode,
  acquisition plots), `reply/3` gives `%{activity: %{entries, aggregated}}`
  for its windows. Live changes come from `step/2`, applied by
  `SecantServiceWeb.HistoryDB`.
  """

  import SecantService.AcquisitionRecorder.Common, only: [busy?: 1, preparing?: 1, prepared?: 1]

  require Logger

  alias SecantService.NodeDBWriter
  alias SecantService.PlotDB.Aggregates
  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.Gaps
  alias SecantService.PlotDB.History
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading
  alias SecantService.SecNodes.Reading.Storage

  @max_entries 1000
  @raw_max_ms 12 * 3_600_000
  @hour_ms 3_600_000
  @classes ~w(run prep held other)
  # no end: a node's clock may run ahead of the server's
  @far_future 32_503_680_000_000

  @type entry :: [integer | nil | String.t() | list]
  @type state :: %{state: :unknown | :idle | :acq | :held, since: integer | nil}

  # -- the states ------------------------------------------------------------

  @doc ~S'The class of a status code: `"run"`, `"prep"`, `"held"`, `"other"`, or nil.'
  def class(code) when is_integer(code) do
    cond do
      preparing?(code) -> "prep"
      busy?(code) -> "run"
      prepared?(code) -> "held"
      true -> "other"
    end
  end

  def class(_code), do: nil

  @doc "The state nothing is known about."
  def unknown, do: %{state: :unknown, since: nil}

  @doc """
  Applies one status reading `{ms, code, text}` to `state`. Returns
  `{state, closed}`: `closed` is the entry the reading ended (or nil), the
  new state's entry starts at `since`. A code that isn't an integer changes
  nothing.
  """
  def step(%{state: s} = state, {ms, code, text}) do
    case {s, class(code)} do
      {_, nil} -> {state, nil}
      {:unknown, "run"} -> {%{state: :acq, since: ms}, nil}
      {:unknown, _} -> {%{state: :idle, since: ms}, nil}
      {:idle, "run"} -> {%{state: :acq, since: ms}, entry(state, ms, nil)}
      {:idle, _} -> {state, nil}
      {:acq, c} when c in ["run", "prep"] -> {state, nil}
      {:acq, "held"} -> {%{state: :held, since: ms}, entry(state, ms, nil)}
      {:held, c} when c in ["run", "prep"] -> {%{state: :acq, since: ms}, entry(state, ms, nil)}
      {:held, "held"} -> {state, nil}
      {_active, "other"} -> {%{state: :idle, since: ms}, entry(state, ms, end_status(code, text))}
    end
  end

  @doc "Ends `state` at `ms` because recording stopped: `{unknown(), closed}`."
  def stop(%{state: :unknown}, _ms), do: {unknown(), nil}
  def stop(state, ms), do: {unknown(), entry(state, max(ms, state.since), nil)}

  @doc "The open entry of `state` (ending nil), or nil when unknown."
  def open_entry(%{state: :unknown}), do: nil
  def open_entry(state), do: entry(state, nil, nil)

  defp entry(%{state: s, since: since}, t1, extra), do: [since, t1, Atom.to_string(s), extra]

  defp end_status(code, _text) when div(code, 100) == 1, do: nil
  defp end_status(code, text), do: [code, text]

  @doc """
  The entries from `init` (the state in force at the first event) and the
  time-ordered `events`: `{ms, code, text}` status readings and
  `{:gap, g0}`, the start of a recording gap. The last entry is open
  (`t1` nil) unless the state became unknown.
  """
  def intervals(events, init \\ unknown()) do
    {state, acc} =
      Enum.reduce(events, {init, []}, fn
        {:gap, g0}, {state, acc} ->
          {state, closed} = stop(state, g0)
          {state, push(acc, closed)}

        {_ms, _code, _text} = reading, {state, acc} ->
          {state, closed} = step(state, reading)
          {state, push(acc, closed)}
      end)

    acc |> push(open_entry(state)) |> Enum.reverse()
  end

  defp push(acc, nil), do: acc
  defp push(acc, entry), do: [entry | acc]

  @doc """
  Joins the active entries (`acq`, `held`, `run`) separated by idle time
  shorter than `res_ms` into runs `[t0, t1, "run", [count, total_ms]]`.
  An acquisition and its holds without idle time between them stay as they
  are, and so does an open entry. A run whose parts include one with an
  unknown count has nil.
  """
  def merge_runs(entries, res_ms) do
    entries
    |> chunk_groups(res_ms)
    |> Enum.flat_map(&emit_group/1)
  end

  # groups: {:active, entries, merged?} or {:idle, entry}
  defp chunk_groups(entries, res_ms) do
    {groups, current, pending} =
      Enum.reduce(entries, {[], nil, nil}, fn [t0, _t1, s, _x] = e, {groups, current, pending} ->
        cond do
          s == "idle" and pending == nil ->
            # held back: the next active entry may join the current group
            {groups, current, e}

          s == "idle" ->
            {flush(groups, current, pending), nil, e}

          current == nil ->
            {flush(groups, nil, pending), {[e], false}, nil}

          open?(current) ->
            {flush(groups, current, pending), {[e], false}, nil}

          pending == nil and contiguous?(current, t0) ->
            {elems, merged?} = current
            {groups, {[e | elems], merged?}, nil}

          pending != nil and contiguous?(current, Enum.at(pending, 0)) and
            Enum.at(pending, 1) == t0 and Enum.at(pending, 1) - Enum.at(pending, 0) < res_ms and
              Enum.at(e, 1) != nil ->
            {elems, _} = current
            {groups, {[e, pending | elems], true}, nil}

          true ->
            {flush(groups, current, pending), {[e], false}, nil}
        end
      end)

    groups |> flush(current, pending) |> Enum.reverse()
  end

  defp open?({[[_t0, nil | _] | _], _}), do: true
  defp open?(_current), do: false

  defp contiguous?({[[_t0, t1 | _] | _], _}, t), do: t1 == t

  defp flush(groups, nil, nil), do: groups
  defp flush(groups, nil, idle), do: [{:idle, idle} | groups]

  defp flush(groups, {elems, merged?}, pending) do
    groups = [{:active, Enum.reverse(elems), merged?} | groups]
    if pending, do: [{:idle, pending} | groups], else: groups
  end

  defp emit_group({:idle, e}), do: [e]
  defp emit_group({:active, elems, false}), do: elems

  defp emit_group({:active, [[t0 | _] | _] = elems, true}) do
    [_, t1 | _] = List.last(elems)
    [[t0, t1, "run", run_extra(elems)]]
  end

  # number of acquisitions and their total duration; an acquisition and the
  # holds it goes on after are one
  defp run_extra(elems) do
    {count, total, known?, _prev} =
      Enum.reduce(elems, {0, 0, true, nil}, fn
        [_t0, _t1, "idle", _], {c, t, k, _} ->
          {c, t, k, "idle"}

        [_t0, _t1, "run", nil], {c, t, _k, _} ->
          {c, t, false, "run"}

        [_t0, _t1, "run", [n, d]], {c, t, k, _} ->
          {c + n, t + d, k, "run"}

        [t0, t1, "acq", _], {c, t, k, prev} ->
          {if(prev == "held", do: c, else: c + 1), t + (t1 - t0), k, "acq"}

        [t0, t1, "held", _], {c, t, k, _} ->
          {c, t + (t1 - t0), k, "held"}
      end)

    if known?, do: [count, total], else: nil
  end

  @doc """
  Turns each stretch of contiguous active entries into one run with an
  unknown count (the aggregate path, where held and acquiring can't be told
  apart), to be counted from the cycles.
  """
  def as_runs(entries) do
    entries
    |> Enum.reduce([], fn
      [_t0, _t1, "idle", _] = e, acc -> [e | acc]
      [t0, t1 | _], [[r0, r1, "run", nil] | rest] when r1 == t0 -> [[r0, t1, "run", nil] | rest]
      [t0, t1 | _], acc -> [[t0, t1, "run", nil] | acc]
    end)
    |> Enum.reverse()
  end

  # -- the readings ------------------------------------------------------------

  # A status reading's code (a guarded cast: NUL-escaped rows have no
  # `value`, and a code that isn't a small number is no code) and its class,
  # in SQL. CASE keeps the cast behind its guards.
  @code_sql """
  CASE WHEN jsonb_typeof(r.value_json -> 'value' -> 0) = 'number' THEN
    CASE WHEN abs((r.value_json -> 'value' ->> 0)::numeric) < 1000000
      THEN floor((r.value_json -> 'value' ->> 0)::numeric)::bigint END
  END
  """

  @class_sql """
  CASE WHEN code >= 340 AND code < 350 THEN 'prep'
    WHEN code >= 300 AND code < 400 THEN 'run'
    WHEN mod(code, 100) >= 50 AND mod(code, 100) < 60 AND div(code, 100) IN (1, 2, 4) THEN 'held'
    ELSE 'other' END
  """

  @readings_sql """
  SELECT r."timestamp" AS ts, r.id, floor(extract(epoch FROM r."timestamp") * 1000)::bigint AS ms,
    #{@code_sql} AS code, r.value_json -> 'value' ->> 1 AS text
  FROM readings r
  WHERE r.parameter_id = $1 AND r."timestamp" >= $2 AND r."timestamp" < $3
  """

  # the last / first reading of a class in [$2, $3)
  @last_sql """
  SELECT ms, code, text FROM (#{@readings_sql}) a
  WHERE code IS NOT NULL AND (#{@class_sql}) = ANY($4)
  ORDER BY ts DESC, id DESC LIMIT 1
  """

  @first_sql """
  SELECT ms, code, text FROM (#{@readings_sql}) a
  WHERE code IS NOT NULL AND (#{@class_sql}) = ANY($4)
  ORDER BY ts, id LIMIT 1
  """

  # The readings of [$2, $3) whose class differs from the one before them,
  # with the first reading after each of the gap ends $4 (and the first one)
  # kept: a resume must not be swallowed by a class that didn't change.
  @transitions_sql """
  SELECT ms, code, text FROM (
    SELECT ms, code, text, ts, id, cls,
      lag(cls) OVER (PARTITION BY seg ORDER BY ts, id) AS prev
    FROM (
      SELECT ms, code, text, ts, id, #{@class_sql} AS cls, width_bucket(ts, $4::timestamp[]) AS seg
      FROM (#{@readings_sql}) a
      WHERE code IS NOT NULL
    ) b
  ) c
  WHERE prev IS DISTINCT FROM cls
  ORDER BY ts, id
  """

  # the last / first time a class occurs in whole hours [$2, $3), from the
  # hourly status aggregates (exact: they keep each code's first and last
  # reading time)
  @agg_last_sql """
  SELECT floor(extract(epoch FROM max(last_at)) * 1000)::bigint FROM (
    SELECT last_at, state AS code FROM reading_member_states_1h
    WHERE parameter_id = $1 AND member = '0' AND bucket >= $2 AND bucket < $3
      AND last_at >= $5
  ) a WHERE (#{@class_sql}) = ANY($4)
  """

  @agg_first_sql """
  SELECT floor(extract(epoch FROM min(first_at)) * 1000)::bigint FROM (
    SELECT first_at, state AS code FROM reading_member_states_1h
    WHERE parameter_id = $1 AND member = '0' AND bucket >= $2 AND bucket < $3
      AND first_at < $5
  ) a WHERE (#{@class_sql}) = ANY($4)
  """

  @doc """
  The last status reading in `[bound, t)` whose class is one of `classes`, as
  `{ms, code, text}`, or nil. `search` is `{parameter id, watermark}`, the
  latter being the time up to which the hourly aggregates are filled. Reads
  at most the current hour and the not yet aggregated time raw; further back
  it finds the time in the hourly aggregates.
  """
  def last_before({param_id, until}, t, bound, classes) do
    bound = bound || 0
    hour = floor_hour(t)

    with nil <- raw_one(@last_sql, param_id, max(bound, hour), t, classes),
         nil <-
           raw_one(@last_sql, param_id, max(bound, until || bound), max(hour, bound), classes) do
      agg_end = if until, do: min(hour, until), else: bound

      if agg_end > bound do
        case agg_one(@agg_last_sql, param_id, floor_hour(bound), agg_end, classes, bound) do
          nil -> nil
          ms -> raw_one(@last_sql, param_id, ms, ms + 1, classes)
        end
      end
    end
  end

  @doc """
  The first status reading after `t` and before `bound` (nil: no end) whose
  class is one of `classes`, as `{ms, code, text}`, or nil. `search` as in
  `last_before/4`.
  """
  def first_after({param_id, until}, t, bound, classes) do
    t = t + 1
    stop = bound || @far_future
    hour = floor_hour(t) + @hour_ms

    with nil <- raw_one(@first_sql, param_id, t, min(hour, stop), classes) do
      agg_end = if until, do: min(stop, until), else: hour

      found =
        if agg_end > hour do
          case agg_one(@agg_first_sql, param_id, hour, agg_end, classes, stop) do
            nil -> nil
            ms -> raw_one(@first_sql, param_id, ms, ms + 1, classes)
          end
        end

      found || raw_one(@first_sql, param_id, max(hour, agg_end), stop, classes)
    end
  end

  defp raw_one(_sql, _param_id, from, to, _classes) when from >= to, do: nil

  # `sql` is always one of this module's constant queries; the values go in
  # as query parameters
  # sobelow_skip ["SQL.Query"]
  defp raw_one(sql, param_id, from, to, classes) do
    case Repo.query!(sql, [param_id, naive(from), naive(to), classes]).rows do
      [[ms, code, text]] -> {ms, code, text}
      [] -> nil
    end
  end

  # `sql` is always one of this module's constant queries; the values go in
  # as query parameters
  # sobelow_skip ["SQL.Query"]
  defp agg_one(sql, param_id, from, to, classes, bound) do
    case Repo.query!(sql, [param_id, naive(from), naive(to), classes, naive(bound)]).rows do
      [[ms]] when is_integer(ms) -> ms
      _ -> nil
    end
  end

  @doc "The status transitions of `param_id` in `[from, to)`, keeping the first after each of `resumes`."
  def transitions(param_id, from, to, resumes \\ []) do
    thresholds = Enum.map([0 | Enum.sort(resumes)], &naive/1)

    Repo.query!(@transitions_sql, [param_id, naive(from), naive(to), thresholds]).rows
    |> Enum.map(fn [ms, code, text] -> {ms, code, text} end)
  end

  # -- the state at a time -------------------------------------------------------

  @doc """
  The state in force at `t`, from the readings before it and after `bound`
  (the end of the last recording gap before `t`), with its true start in
  `since`.
  """
  def state_at(search, t, bound) do
    case last_before(search, t, bound, @classes) do
      nil -> unknown()
      {_ms, code, _} -> state_from_class(search, class(code), t, bound)
    end
  end

  defp state_from_class(search, "run", t, bound), do: acquiring(search, t, bound)
  defp state_from_class(search, "other", t, bound), do: idle(search, t, bound)

  defp state_from_class(search, "prep", t, bound) do
    case last_before(search, t, bound, ~w(run held other)) do
      {_, code, _} when is_integer(code) ->
        if class(code) == "other",
          do: idle(search, t, bound),
          else: acquiring(search, t, bound)

      nil ->
        idle(search, t, bound)
    end
  end

  defp state_from_class(search, "held", t, bound) do
    case last_before(search, t, bound, ~w(run other)) do
      {_, code, _} ->
        if class(code) == "run" do
          since =
            case last_before(search, t, bound, ~w(run prep other)) do
              {ms, _, _} -> first_ms(search, ms, t, ~w(held))
              nil -> first_ms(search, bound - 1, t, ~w(held))
            end

          %{state: :held, since: since}
        else
          idle(search, t, bound)
        end

      nil ->
        idle(search, t, bound)
    end
  end

  defp acquiring(search, t, bound) do
    since =
      case last_before(search, t, bound, ~w(held other)) do
        {ms, code, _} ->
          classes = if class(code) == "held", do: ~w(run prep), else: ~w(run)
          first_ms(search, ms, t, classes)

        nil ->
          first_ms(search, (bound || 0) - 1, t, ~w(run))
      end

    %{state: :acq, since: since}
  end

  defp idle(search, t, bound) do
    since =
      case last_before(search, t, bound, ~w(run)) do
        {ms, _, _} -> first_ms(search, ms, t, ~w(other))
        nil -> first_ms(search, (bound || 0) - 1, t, @classes)
      end

    %{state: :idle, since: since}
  end

  # the first reading after `after_ms`, before `t`: there always is one
  defp first_ms(search, after_ms, t, classes) do
    case first_after(search, after_ms, t + 1, classes) do
      {ms, _, _} -> ms
      nil -> t
    end
  end

  @doc """
  The true end of the open `entry` that is still in force at `t`: the first
  reading after `t`, before `bound` (the next recording gap's start), that
  ends its state. Without one it ends at `bound`, or stays open (ongoing).
  """
  def close_at(search, [t0, nil, s, nil] = entry, t, bound) do
    classes =
      case s do
        "acq" -> ~w(held other)
        "held" -> ~w(run prep other)
        "idle" -> ~w(run)
        _ -> []
      end

    case classes != [] and first_after(search, t, bound, classes) do
      {ms, code, text} ->
        {_, closed} = step(%{state: String.to_existing_atom(s), since: t0}, {ms, code, text})
        closed || entry

      _ when is_integer(bound) ->
        [t0, bound, s, nil]

      _ ->
        entry
    end
  end

  def close_at(_search, entry, _t, _bound), do: entry

  # -- a window ------------------------------------------------------------------

  @doc """
  The entries of `source` (`SecantService.Acquisition.activity_source/2`)
  for the window `[from, to]` (Unix ms; nil `from`: the session's start, nil
  `to`: now), as `%{entries: [...], aggregated: boolean}`.

  With `live: true` the status readings the node's writer has received but
  not stored yet (`SecantService.NodeDBWriter.pending/2`) count too, so a
  plot opened right after `go` sees the BUSY reading.
  """
  def window(%{status_parameter: param} = source, from, to, opts \\ []) do
    from = from || Builders.plot_start_ms(param)
    to = to || now_ms()
    gaps = gaps(param.id)
    res = max(div(to - from, @max_entries), 1)

    # read once: every search before and after the window needs it
    search = {param.id, watermark()}
    init = state_at(search, from, bound_before(gaps, from))
    gap_events = for [g0 | _] <- gaps, g0 > from and g0 <= to, do: {:gap, g0}
    resumes = for [_g0, g1 | _] <- gaps, is_integer(g1), g1 > from and g1 <= to, do: g1

    {readings, aggregated?} =
      if to - from <= @raw_max_ms do
        {transitions(param.id, from, to + 1, resumes), false}
      else
        bucketed(param, from, to, resumes, res)
      end

    readings = readings ++ pending(source, from, readings, Keyword.get(opts, :live, false))

    entries =
      (gap_events ++ readings)
      |> Enum.sort_by(&event_ms/1)
      |> intervals(init)
      |> close_last(search, to, bound_after(gaps, to))

    entries =
      if aggregated? do
        entries |> as_runs() |> count_runs(source, from, to, res) |> merge_runs(res)
      else
        merge_runs(entries, res)
      end

    %{entries: entries, aggregated: aggregated?}
  end

  # the readings not stored yet, after the stored ones
  defp pending(_source, _from, _readings, false), do: []

  defp pending(%{sec_node_id: node, status_parameter: param}, from, readings, true) do
    stored_until =
      Enum.reduce(readings, from, fn {ms, _, _}, acc -> max(ms, acc) end)

    node |> NodeDBWriter.pending([param.id]) |> pending_events(stored_until)
  end

  @doc false
  # writer rows (`Reading.Storage.to_row/4`) as status readings after `after_ms`
  def pending_events(rows, after_ms) do
    for row <- rows,
        [code, text | _] <- [Storage.raw_value(struct(Reading, row))],
        ms = DateTime.to_unix(row.timestamp, :millisecond),
        ms > after_ms,
        do: {ms, code, text}
  end

  defp event_ms({:gap, g0}), do: g0
  defp event_ms({ms, _code, _text}), do: ms

  defp close_last([], _search, _to, _bound), do: []

  defp close_last(entries, search, to, bound) do
    {last, [rest_last]} = Enum.split(entries, -1)
    last ++ [close_at(search, rest_last, to, bound)]
  end

  # The window's status codes from the aggregates at a round bucket width of
  # at least `res`: each code's first and last time in a bucket is a
  # reading, which keeps the state in buckets without readings as it was.
  # The tail after the last materialized bucket is read raw.
  defp bucketed(param, from, to, resumes, res) do
    width = History.bucket_width(to - from, @max_entries) |> max(res) |> round_minutes()

    case Aggregates.states(param, from, to, width) do
      {:ok, %{buckets: buckets, materialized_until: until}} ->
        events =
          buckets
          |> Enum.filter(&(&1.member == "0"))
          |> Enum.group_by(& &1.bucket)
          |> Enum.flat_map(fn {_bucket, codes} -> bucket_events(codes) end)
          |> Enum.filter(fn {ms, _, _} -> ms >= from and ms <= to end)

        # the buckets given are the whole ones that end by the watermark (and
        # by `to`); a bucket without readings isn't given, so the covered
        # time ends at the last whole bucket, not at the last bucket given
        tail_from =
          case until do
            nil -> from
            until -> until |> ms_of() |> min(to) |> bucket_floor(width) |> max(from)
          end

        tail = if tail_from <= to, do: transitions(param.id, tail_from, to + 1, resumes), else: []
        {Enum.sort_by(events, &elem(&1, 0)) ++ tail, true}

      {:error, _} ->
        {transitions(param.id, from, to + 1, resumes), false}
    end
  end

  # A bucket's codes as readings at their first and last time. A bucket that
  # was acquiring at some point counts as acquiring from its first to its
  # last busy reading: the other codes in between are left out, so single
  # shots close together join into a run instead of leaving an idle stretch
  # per bucket.
  defp bucket_events(codes) do
    busy = for %{state: c} = b <- codes, class(c) in ["run", "prep"], do: b

    {lo, hi} =
      case busy do
        [] ->
          {nil, nil}

        _ ->
          {busy |> Enum.map(&ms_of(&1.first_at)) |> Enum.min(),
           busy |> Enum.map(&ms_of(&1.last_at)) |> Enum.max()}
      end

    for %{state: code, first_at: a, last_at: b} <- codes,
        at <- Enum.uniq([ms_of(a), ms_of(b)]),
        lo == nil or class(code) in ["run", "prep"] or at < lo or at > hi,
        do: {at, code, nil}
  end

  defp ms_of(%DateTime{} = t), do: DateTime.to_unix(t, :millisecond)

  # time_bucket's buckets of intervals start at 2000-01-03 UTC and every
  # `width` from there
  @bucket_origin 946_857_600_000
  defp bucket_floor(ms, width),
    do: @bucket_origin + Integer.floor_div(ms - @bucket_origin, width) * width

  defp round_minutes(ms) when rem(ms, 60_000) == 0, do: ms
  defp round_minutes(ms), do: (div(ms, 60_000) + 1) * 60_000

  # count and total of each run from the recorded cycles, if the controller
  # has any
  defp count_runs(
         entries,
         %{cycles?: true, sec_node_id: node, controller: controller},
         from,
         to,
         res
       ) do
    now = now_ms()

    cycles =
      node
      |> SecNodes.controller_cycles_in_window!(controller, dt(from - res), dt(to + res))
      |> Enum.map(fn c ->
        {DateTime.to_unix(c.started_at, :millisecond),
         if(c.ended_at, do: DateTime.to_unix(c.ended_at, :millisecond), else: now)}
      end)

    Enum.map(entries, fn
      [t0, t1, "run", nil] ->
        stop = t1 || now
        mine = for {a, b} <- cycles, a < stop + res and b > t0 - res, do: b - a
        [t0, t1, "run", if(mine == [], do: nil, else: [length(mine), Enum.sum(mine)])]

      e ->
        e
    end)
  end

  defp count_runs(entries, _source, _from, _to, _res), do: entries

  # -- gaps ------------------------------------------------------------------------

  defp gaps(param_id) do
    case Gaps.for_param(param_id, nil, nil) do
      {:spans, gaps} -> gaps
      :no_spans -> []
    end
  end

  # the end of the last gap that starts by `t` (`t` itself inside a gap)
  defp bound_before(gaps, t) do
    gaps
    |> Enum.filter(fn [g0 | _] -> g0 <= t end)
    |> Enum.map(fn [_g0, g1 | _] -> if g1 == nil, do: t, else: min(g1, t) end)
    |> Enum.max(fn -> 0 end)
  end

  # the start of the first gap that ends after `t` (`t` itself inside one)
  defp bound_after(gaps, t) do
    gaps
    |> Enum.filter(fn [_g0, g1 | _] -> g1 == nil or g1 > t end)
    |> Enum.map(fn [g0 | _] -> max(g0, t) end)
    |> Enum.min(fn -> nil end)
  end

  # -- what the plots are sent ----------------------------------------------------

  @doc """
  Puts the activity of `source` on a covered plot's first load, as
  `option._activity`. `window` is `{mode, from_ms, to_ms}` of the load. Other
  plots, and a nil source, are returned as they are.
  """
  def put(plot, nil, _window), do: plot

  def put(%{option: option} = plot, source, {mode, from, to}) do
    if covered?(plot) do
      case safely(fn -> window(source, from, to, live: mode != :historical) end) do
        {:ok, %{entries: entries, aggregated: aggregated}} ->
          payload = %{entries: entries, aggregated: aggregated, controller: source.controller}
          %{plot | option: Map.put(option, :_activity, payload)}

        :error ->
          plot
      end
    else
      plot
    end
  end

  def put(plot, _source, _window), do: plot

  @doc """
  What a plot's first load in `mode` covers: a historical plot all of its
  session, a live one its default range up to now (as its gaps).
  """
  def load_window(:historical), do: {:historical, nil, nil}

  def load_window(mode) do
    {from_ms, _to_ms, _buttons, _active} = Builders.default_live_range_ms()
    {mode, from_ms, nil}
  end

  @doc """
  The activity for a reply of a plot that has it, else `%{}`:
  `%{activity: %{entries, aggregated, from, to}}`, `from` and `to` the
  window it covers as asked (nil: from the plot's start, up to now).
  """
  def reply(plot, source, window)
  def reply(_plot, nil, _window), do: %{}

  def reply(%{option: %{_activity: _}}, source, {from, to}) do
    case safely(fn -> window(source, from, to) end) do
      {:ok, activity} ->
        %{
          activity:
            activity |> Map.take([:entries, :aggregated]) |> Map.merge(%{from: from, to: to})
        }

      :error ->
        %{}
    end
  end

  def reply(_plot, _source, _window), do: %{}

  # The strip is an addition to a plot: its failure leaves the plot without
  # it, it does not fail the plot's load or reply.
  defp safely(fun) do
    {:ok, fun.()}
  rescue
    e ->
      Logger.error("Acquisition activity failed: " <> Exception.format(:error, e, __STACKTRACE__))
      :error
  end

  @doc """
  Whether a plot shows the strip: number lines, heatmaps and their Lines
  mode (they carry `_gaps`), and acquisition plots.
  """
  def covered?(%{plot_type: :acquisition}), do: true
  def covered?(%{option: %{_gaps: _}}), do: true
  def covered?(_plot), do: false

  # -- helpers -------------------------------------------------------------------

  defp watermark do
    case Aggregates.materialized_until("reading_member_states_1h") do
      nil -> nil
      until -> DateTime.to_unix(until, :millisecond)
    end
  end

  defp floor_hour(ms), do: div(ms, @hour_ms) * @hour_ms

  defp naive(ms), do: ms |> trunc() |> DateTime.from_unix!(:millisecond) |> DateTime.to_naive()
  defp dt(ms), do: ms |> trunc() |> DateTime.from_unix!(:millisecond)

  defp now_ms, do: System.os_time(:millisecond)
end
