defmodule SecantServiceWeb.Components.XYPlot.Points do
  @moduledoc """
  The points of an x–y plot (`SecantServiceWeb.Components.XYPlot`) and
  their series, without the component: what a load gives the chart, and
  how a batch of live reports extends it.

  A point is `{t_us, x, y, series_key}`. A series is keyed by the raw value
  of the `series` quantity (nil without one), takes the next ordinal when
  it first appears, and is drawn in colour `ordinal mod 12`. Only the latest
  12 series are drawn in their colours with a legend entry; older ones are
  muted.

  ## Live reports

  `apply_batch/3` takes the reports of one plot-data batch, `[[value,
  %{t: s}]]` per quantity (or `%{t_us: µs}`, for readings not yet stored), and works through them in a fixed order:
  segment reports (a change of value resets the plot), series reports
  (they advance the series in force), then `x` and `y`, paired as the load
  pairs them: by the stored timestamp (`trunc(t * 1_000_000)`), keeping an
  unmatched reading until its partner arrives in a later batch, or as-of
  against the latest `x` at or before the `y` (of the latest 2 000). Reports at or before what the load covered
  (`until`) are skipped, and so are those of a quantity at or before its
  newest report applied: the readings a load took from the node's writer
  come again in the next batches, and a reading is never drawn twice.
  """

  import SecantService.Util, only: [is_node_time: 1]

  alias SecantService.PlotDB.XY.Quantity
  alias SecantServiceWeb.ValueFormat

  @colours 12
  # series values kept for points that come late
  @max_series_changes 100
  # unmatched readings kept for a partner in a later batch, and x readings
  # kept for as-of pairing, at most
  @max_pending 2_000

  defstruct until: 0,
            # per role, the time of the newest report applied
            seen: %{},
            from: 0,
            segment: nil,
            series_value: nil,
            # the latest values of `series` with their times, oldest first
            series_history: [],
            ordinals: %{},
            count: 0,
            muted: 0,
            pending_x: %{},
            pending_y: %{},
            # the latest x readings, oldest first, for as-of pairing
            recent_x: [],
            sent: 0

  @doc """
  The state after a load: `rows` are `{t_us, x, y, series_key}` in time
  order. Returns `{state, series}`, `series` as the chart takes it.

  `info`: `until` (the newest loaded point), `from`, `segment` (`{start,
  value}`), `series_history` (the latest values of `series` and when they
  took them, `[{t_us, value}]` oldest first), `recent_x` (the stored x
  readings as-of pairing starts from, oldest first), `unmatched` (`%{x:,
  y:}`, the stored readings after `until`, which exact pairing keeps for a
  partner), and of a recorded plot `origin` (Unix ms): each point then carries
  its time as well, in ms since that. `previous`: the state of the points this load replaces in the
  same plot, whose series keep their keys and colours.
  """
  def loaded(config, rows, %{until: until} = info, previous \\ nil) do
    from = info[:from] || 0
    segment = info[:segment]
    unmatched = info[:unmatched] || %{x: [], y: []}

    state =
      carry(
        %__MODULE__{
          until: until,
          from: from,
          segment: segment,
          series_value: info[:series_value],
          series_history: history(info, from),
          # a segment or series report not yet stored may be older than the
          # newest loaded point: those count from the value the load found
          seen:
            Map.merge(
              %{segment: since(segment, from), series: series_since(info, from)},
              marks(unmatched)
            ),
          pending_x: Map.new(unmatched.x),
          pending_y: Map.new(unmatched.y),
          recent_x: info[:recent_x] || []
        },
        previous,
        rows
      )

    {state, groups} = group(state, rows, info[:origin])

    {%{state | muted: max(state.count - @colours, 0), sent: length(rows)},
     entries(config, state, groups)}
  end

  @doc """
  Extends the plot with one batch of live reports, `%{x: reports, y: …,
  series: …, segment: …}`. Returns `{state, events}`, events in order:
  `:reset` (the segment changed; the chart empties) and `{:add, series,
  muted_keys}` (the `k` of the series muted since).
  """
  def apply_batch(%__MODULE__{} = state, reports, config) do
    {state, events} = segments(state, Map.get(reports, :segment, []), config)
    {state, changes} = series_changes(state, Map.get(reports, :series, []), config)
    history = add_changes(state.series_history, changes)
    {state, pairs} = pair(state, Map.get(reports, :x, []), Map.get(reports, :y, []), config)

    from = segment_start(state)

    points =
      pairs
      |> Enum.filter(fn {t, x, y} -> t >= from and drawable?(x, y, config) end)
      |> Enum.map(fn {t, x, y} -> {t, x, y, series_at(history, t)} end)

    state = %{state | series_history: history, series_value: last_series(state, history)}

    case points do
      [] ->
        {state, events}

      points ->
        before = state.muted
        {state, groups} = group(state, points)
        muted = max(state.count - @colours, 0)
        state = %{state | muted: muted, sent: state.sent + length(points)}

        newly_muted = Enum.to_list(before..(muted - 1)//1)

        {state, events ++ [{:add, entries(config, state, groups), newly_muted}]}
    end
  end

  @doc "The number of colours, and so of series drawn in their own colour."
  def colours, do: @colours

  @doc "The number of series values kept with their times."
  def max_series_changes, do: @max_series_changes

  @doc "The number of x readings as-of pairing keeps."
  def max_recent_x, do: @max_pending

  # the stored readings waiting for a partner come again from the writer
  # when stored meanwhile: marked as applied
  defp marks(unmatched) do
    for {role, [_ | _] = readings} <- unmatched,
        into: %{},
        do: {role, readings |> List.last() |> elem(0)}
  end

  defp since({start, _value}, _from), do: start
  defp since(nil, from), do: from

  # the series of the same segment keep their ordinals (of those still
  # shown), and new ones count on
  # (also of a series whose points are not stored yet: the one in force,
  # and those that started after the newest loaded point)
  defp carry(state, %__MODULE__{} = old, rows) do
    if segment_value(old.segment) == segment_value(state.segment) do
      newer = for {t, v} <- old.series_history, t > state.until, do: v
      keys = MapSet.new([old.series_value | newer] ++ Enum.map(rows, &elem(&1, 3)))
      %{state | ordinals: Map.filter(old.ordinals, fn {k, _} -> k in keys end), count: old.count}
    else
      state
    end
  end

  defp carry(state, nil, _rows), do: state

  defp segment_value({_start, value}), do: value
  defp segment_value(nil), do: nil

  @doc """
  The name of a series: the series module's name and the value, an enum
  value by its member; the `y` name without a series quantity.
  """
  def series_name(%{series: nil, y_name: y_name}, _key), do: y_name

  def series_name(%{series: %Quantity{datainfo: datainfo}, series_name: name}, key),
    do: "#{name} #{format(key, datainfo)}"

  defp format(nil, _datainfo), do: "—"

  defp format(key, %{"type" => "enum"} = datainfo) when is_integer(key),
    do: ValueFormat.enum_name(key, datainfo)

  defp format(key, _datainfo) when is_float(key), do: ValueFormat.number(key)
  defp format(key, _datainfo), do: to_string(key)

  # -- segments ---------------------------------------------------------------

  # a change of the segment value resets the plot: what is older goes; an
  # empty value ("") is no change (as in `XY.segment_start/2`)
  defp segments(state, reports, config) do
    {state, values} = fresh(state, :segment, values(reports, config.segment))

    values
    |> Enum.reject(fn {_t, v} -> v == "" end)
    |> Enum.reduce({state, []}, fn {t, v}, {state, events} ->
      case state.segment do
        {_start, ^v} ->
          {state, events}

        _ ->
          reset = %{
            state
            | segment: {t, v},
              ordinals: %{},
              count: 0,
              muted: 0,
              pending_x: %{},
              pending_y: %{},
              sent: 0
          }

          {reset, [:reset | events] |> Enum.uniq()}
      end
    end)
  end

  defp segment_start(%{segment: {start, _}}), do: start
  defp segment_start(_state), do: 0

  # -- series -------------------------------------------------------------------

  defp series_changes(state, reports, config),
    do: fresh(state, :series, values(reports, config.series))

  defp history(%{series_history: history}, _from), do: history
  defp history(%{series_value: nil}, _from), do: []
  defp history(%{series_value: value} = info, from), do: [{info[:series_since] || from, value}]
  defp history(_info, _from), do: []

  # when the value in force took it
  defp series_since(info, from) do
    case history(info, from) do
      [] -> from
      history -> history |> List.last() |> elem(0)
    end
  end

  # the reports that change the value, the latest @max_series_changes kept
  # (a node may report its unchanged value at every poll)
  defp add_changes(history, reports) do
    reports
    |> Enum.reduce(Enum.reverse(history), fn
      {_t, v}, [{_, v} | _] = acc -> acc
      change, acc -> [change | acc]
    end)
    |> Enum.take(@max_series_changes)
    |> Enum.reverse()
  end

  # the series in force at `t`: the latest value at or before it, also for a
  # point that comes after a newer change (its y from a slower module)
  defp series_at([], _t), do: nil

  defp series_at([{_, first} | _] = history, t) do
    Enum.reduce_while(history, first, fn
      {ct, v}, _acc when ct <= t -> {:cont, v}
      _, acc -> {:halt, acc}
    end)
  end

  defp last_series(state, []), do: state.series_value
  defp last_series(_state, history), do: history |> List.last() |> elem(1)

  # -- pairing ----------------------------------------------------------------

  defp pair(state, x_reports, y_reports, %{pair: :exact} = config) do
    {state, xs} = fresh(state, :x, values(x_reports, config.x))
    {state, ys} = fresh(state, :y, values(y_reports, config.y))
    exact(state, xs, ys)
  end

  # every x is a candidate, also one at or before the newest loaded point:
  # it only pairs, and a y not yet stored may need it
  defp pair(state, x_reports, y_reports, %{pair: {:asof, ms}} = config) do
    {state, ys} = fresh(state, :y, values(y_reports, config.y))
    asof(state, values(x_reports, config.x), ys, ms * 1000)
  end

  defp exact(state, xs, ys) do
    {px, py, pairs} =
      Enum.reduce(xs, {state.pending_x, state.pending_y, []}, fn {t, x}, {px, py, pairs} ->
        case Map.pop(py, t) do
          {nil, py} -> {Map.put(px, t, x), py, pairs}
          {y, py} -> {px, py, [{t, x, y} | pairs]}
        end
      end)

    {px, py, pairs} =
      Enum.reduce(ys, {px, py, pairs}, fn {t, y}, {px, py, pairs} ->
        case Map.pop(px, t) do
          {nil, px} -> {px, Map.put(py, t, y), pairs}
          {x, px} -> {px, py, [{t, x, y} | pairs]}
        end
      end)

    pairs = Enum.sort_by(pairs, &elem(&1, 0))

    # an unmatched reading older than the newest pair will find no partner
    newest = if pairs == [], do: nil, else: pairs |> List.last() |> elem(0)

    {%{state | pending_x: prune(px, newest), pending_y: prune(py, newest)}, pairs}
  end

  defp prune(pending, newest) do
    pending = if newest, do: Map.reject(pending, fn {t, _} -> t < newest end), else: pending

    if map_size(pending) > @max_pending,
      do: pending |> Enum.sort() |> Enum.take(-@max_pending) |> Map.new(),
      else: pending
  end

  # each y with the latest x at or before it, within the tolerance: one walk
  # through the x readings kept (from the load and earlier batches) and
  # this batch's, so a y that comes late still finds the x read before it
  defp asof(state, xs, ys, tolerance) do
    # in time order, once each: the stored ones the load gave and the
    # writer's readings overlap
    candidates =
      if xs == [],
        do: state.recent_x,
        else: (state.recent_x ++ xs) |> Enum.sort_by(&elem(&1, 0)) |> Enum.dedup_by(&elem(&1, 0))

    {_rest, _current, pairs} =
      Enum.reduce(ys, {candidates, nil, []}, fn {t, y}, {rest, current, pairs} ->
        {rest, current} = latest_x(rest, current, t)

        case current do
          {tx, x} when t - tx <= tolerance -> {rest, current, [{t, x, y} | pairs]}
          _ -> {rest, current, pairs}
        end
      end)

    {%{state | recent_x: Enum.take(candidates, -@max_pending)}, Enum.reverse(pairs)}
  end

  defp latest_x([{tx, _} = x | rest], _current, t) when tx <= t, do: latest_x(rest, x, t)
  defp latest_x(rest, current, _t), do: {rest, current}

  # the values of a role newer than the load and than the role's newest
  # report applied, and the state with that mark moved on; one mark per
  # role, as a partner of an exact pair may come a batch later
  defp fresh(state, role, values) do
    mark = Map.get(state.seen, role, state.until)

    case Enum.reject(values, fn {t, _} -> t <= mark end) do
      [] -> {state, []}
      new -> {%{state | seen: Map.put(state.seen, role, new |> List.last() |> elem(0))}, new}
    end
  end

  defp drawable?(x, y, config),
    do: not (config.x_log and x <= 0) and not (config.y_log and y <= 0)

  # [{t_us, value}] of the reports with a value of the quantity's kind
  defp values(_reports, nil), do: []

  defp values(reports, quantity) do
    reports
    |> Enum.flat_map(fn
      [raw, %{t_us: t}] when is_integer(t) -> value_at(quantity, raw, t)
      [raw, %{t: t}] when is_node_time(t) -> value_at(quantity, raw, trunc(t * 1_000_000))
      _ -> []
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp value_at(quantity, raw, t) do
    case Quantity.value(quantity, raw) do
      nil -> []
      v -> [{t, v}]
    end
  end

  # -- series bookkeeping -----------------------------------------------------

  # points grouped by series in order of first appearance; new series get
  # the next ordinals
  defp group(state, points, origin \\ nil) do
    {state, by_key, order} =
      Enum.reduce(points, {state, %{}, []}, fn {t, x, y, key}, {state, by_key, order} ->
        point = if origin, do: [x, y, div(t, 1000) - origin], else: [x, y]

        state =
          if Map.has_key?(state.ordinals, key),
            do: state,
            else: %{
              state
              | ordinals: Map.put(state.ordinals, key, state.count),
                count: state.count + 1
            }

        {by_key, order} =
          case Map.fetch(by_key, key) do
            {:ok, ps} -> {Map.put(by_key, key, [point | ps]), order}
            :error -> {Map.put(by_key, key, [point]), [key | order]}
          end

        {state, by_key, order}
      end)

    groups =
      order
      |> Enum.reverse()
      |> Enum.map(fn key -> {key, by_key |> Map.fetch!(key) |> Enum.reverse()} end)

    {state, groups}
  end

  defp entries(config, state, groups) do
    muted = max(state.count - @colours, 0)

    Enum.map(groups, fn {key, points} ->
      ordinal = Map.fetch!(state.ordinals, key)

      %{
        k: ordinal,
        name: series_name(config, key),
        c: rem(ordinal, @colours),
        muted: ordinal < muted,
        points: points
      }
    end)
  end
end
