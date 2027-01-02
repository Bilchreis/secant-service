defmodule SecantServiceWeb.Components.XYPlot.Points do
  @moduledoc """
  The points of an x–y plot and their series: what a load gives the chart, and how a batch of live
  reports extends it.

  A point is `{t_us, x, y, series_key}`. A series is keyed by the raw value of the `series` quantity
  (nil without one) and takes the next ordinal when it first appears, by which the chart picks its
  colour.

  A reading is never drawn twice, although those that a load took from the node's writer come again
  in the next batches: reports of a quantity at or before the newest one applied, or before the end
  of the load (`until`), are skipped.
  """

  import SecantService.Util, only: [is_node_time: 1, node_time_us: 1]

  alias SecantService.PlotDB.XY.Quantity
  alias SecantServiceWeb.ValueFormat

  # series values kept for points that come late
  @max_series_changes 100
  # readings kept to be paired with later ones
  @max_pending 2_000

  defstruct until: 0,
            # the time of the newest report applied, per role
            seen: %{},
            from: 0,
            segment: nil,
            series_value: nil,
            # `[{t_us, value}]`, oldest first
            series_history: [],
            ordinals: %{},
            count: 0,
            pending_x: %{},
            pending_y: %{},
            # for as-of pairing, oldest first
            recent_x: [],
            sent: 0

  @doc """
  The state after a load of `rows`, points in time order. Returns `{state, series}`, `series` as the
  chart takes it. `previous` is the state this load replaces in the same plot: its series keep their
  keys and colours.

  `info`, times being µs and lists of `{t_us, value}` oldest first:

    * `until`, `from`: the newest loaded point, and the start of the load;
    * `segment`: `{start, value}`;
    * `series_value`, `series_history`: the series in force, and the latest ones with their times;
    * `recent_x`: the stored x readings that as-of pairing starts from;
    * `unmatched`: `%{x:, y:}`, the stored readings after `until`, which exact pairing keeps for a
      partner;
    * `origin` (Unix ms), of a historical plot: each point then carries its time, in ms since that.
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
          # not from `until`: a segment or series report not yet stored may be older than that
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

    {%{state | sent: length(rows)}, entries(config, state, groups)}
  end

  @doc """
  Extends the plot with one batch of live reports, `%{x: reports, y: …, series: …, segment: …}`, a
  report being `[value, %{t: seconds}]` or, if not yet stored, `[value, %{t_us: µs}]`. Returns
  `{state, events}`, events in order: `:reset` (the segment changed; the chart empties) and `{:add,
  series}`.

  `x` and `y` are paired as `SecantService.PlotDB.XY` pairs them, an unmatched reading also with one
  of a later batch.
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
        {state, groups} = group(state, points)
        state = %{state | sent: state.sent + length(points)}
        {state, events ++ [{:add, entries(config, state, groups)}]}
    end
  end

  @doc "How many series values are kept with their times."
  def max_series_changes, do: @max_series_changes

  @doc "How many readings are kept to be paired with later ones."
  def max_recent_x, do: @max_pending

  # the newest stored reading waiting for a partner counts as applied: it may come again from the
  # writer
  defp marks(unmatched) do
    for {role, [_ | _] = readings} <- unmatched,
        into: %{},
        do: {role, readings |> List.last() |> elem(0)}
  end

  defp since({start, _value}, _from), do: start
  defp since(nil, from), do: from

  # in the same segment the series still shown keep their ordinals, also those whose points are not
  # stored yet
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
  The name of a series: that of the series quantity and the value, an enum value by its member;
  the `y` name without a series quantity.
  """
  def series_name(%{series: nil, y_name: y_name}, _key), do: y_name

  def series_name(%{series: %Quantity{datainfo: datainfo}, series_name: name}, key),
    do: "#{name} #{format(key, datainfo)}"

  defp format(nil, _datainfo), do: "—"

  defp format(key, %{"type" => "enum"} = datainfo) when is_integer(key),
    do: ValueFormat.enum_name(key, datainfo)

  defp format(key, _datainfo) when is_float(key), do: ValueFormat.number(key)
  defp format(key, _datainfo), do: to_string(key)

  # an empty value ("") is no change, as in `XY.segment_start/2`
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

  defp series_changes(state, reports, config),
    do: fresh(state, :series, values(reports, config.series))

  defp history(%{series_history: history}, _from), do: history
  defp history(%{series_value: nil}, _from), do: []
  defp history(%{series_value: value} = info, from), do: [{info[:series_since] || from, value}]
  defp history(_info, _from), do: []

  defp series_since(info, from) do
    case history(info, from) do
      [] -> from
      history -> history |> List.last() |> elem(0)
    end
  end

  # only the changes, as a node may report its unchanged value at every poll
  defp add_changes(history, reports) do
    reports
    |> Enum.reduce(Enum.reverse(history), fn
      {_t, v}, [{_, v} | _] = acc -> acc
      change, acc -> [change | acc]
    end)
    |> Enum.take(@max_series_changes)
    |> Enum.reverse()
  end

  # a point can come after a newer change, when its y is from a slower module
  defp series_at([], _t), do: nil

  defp series_at([{_, first} | _] = history, t) do
    Enum.reduce_while(history, first, fn
      {ct, v}, _acc when ct <= t -> {:cont, v}
      _, acc -> {:halt, acc}
    end)
  end

  defp last_series(state, []), do: state.series_value
  defp last_series(_state, history), do: history |> List.last() |> elem(1)

  defp pair(state, x_reports, y_reports, %{pair: :exact} = config) do
    {state, xs} = fresh(state, :x, values(x_reports, config.x))
    {state, ys} = fresh(state, :y, values(y_reports, config.y))
    exact(state, xs, ys)
  end

  # also an x at or before the newest loaded point, which a y not yet stored may need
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

  # each y with the latest x at or before it, within the tolerance
  defp asof(state, xs, ys, tolerance) do
    # in time order, once each: the stored ones and the writer's overlap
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

  # The values newer than the newest one applied, per role, as the partner of an exact pair may come
  # a batch later.
  defp fresh(state, role, values) do
    mark = Map.get(state.seen, role, state.until)

    case Enum.reject(values, fn {t, _} -> t <= mark end) do
      [] -> {state, []}
      new -> {%{state | seen: Map.put(state.seen, role, new |> List.last() |> elem(0))}, new}
    end
  end

  defp drawable?(x, y, config),
    do: not (config.x_log and x <= 0) and not (config.y_log and y <= 0)

  # `[{t_us, value}]` of the reports with a value of the quantity's kind
  defp values(_reports, nil), do: []

  defp values(reports, quantity) do
    reports
    |> Enum.flat_map(fn
      [raw, %{t_us: t}] when is_integer(t) -> value_at(quantity, raw, t)
      [raw, %{t: t}] when is_node_time(t) -> value_at(quantity, raw, node_time_us(t))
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

  # points by series in order of first appearance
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
    Enum.map(groups, fn {key, points} ->
      %{k: Map.fetch!(state.ordinals, key), name: series_name(config, key), points: points}
    end)
  end
end
