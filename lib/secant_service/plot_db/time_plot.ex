defmodule SecantService.PlotDB.TimePlot do
  @moduledoc """
  The plot of a parameter or module over time, built from its lines (see
  `SecantService.PlotDB.lines/1`): the value, and for a Drivable or
  Calibratable its setpoint and extra lines.

  The value's type picks the drawing: numbers as lines, enums as state
  bands, short numeric arrays as a time × index heatmap (long ones as their
  latest reading, see `ArrayLatest`), structs as one row per field.

  The plot map carries `lines`, `%{parameter name => %{series:, dtype:}}`,
  so live readings and zoomed windows of a parameter find the series they
  belong to (see `SecantService.PlotDB.trace_updates/3`).

  Number-line plots and numeric array plots (not setpoints) also carry the
  gaps of their session (`_gaps` on the option, see
  `SecantService.PlotDB.Gaps`), where the chart breaks its lines and ends
  its heatmap rows.
  """

  alias SecantService.PlotDB.Bands
  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.DTypePlot
  alias SecantService.PlotDB.DTypes.ArrayHeatmap
  alias SecantService.PlotDB.DTypes.ArrayLatest
  alias SecantService.PlotDB.DTypes.Enum, as: EnumDType
  alias SecantService.PlotDB.DTypes.Scalar
  alias SecantService.PlotDB.DTypes.Struct, as: StructDType
  alias SecantService.PlotDB.Gaps
  alias SecantService.PlotDB.Trace

  # longer ones are plotted as their latest reading
  @max_array_len 100

  @doc "The longest array whose elements are plotted over time: every window reads it whole."
  def max_array_len, do: @max_array_len

  # the height a plot on panels is laid out for until `fit_height/2` knows
  # the real one
  @panel_height 340

  @doc "The plot of `lines` (value first), or `:not_plottable`."
  def build([%{param: value} | _] = lines, mode) do
    case DTypePlot.for_datainfo(value.datainfo) do
      nil -> :not_plottable
      dtype -> build(dtype, lines, mode)
    end
  end

  def build([], _mode), do: :not_plottable

  # a heatmap has room for the value only
  defp build(ArrayHeatmap, [value | _], mode) do
    {vals, ts, resolution} = fetch(value, mode)
    array_len = ArrayHeatmap.max_len(vals)

    # a long reading inside the window: plot the latest reading instead
    if array_len > @max_array_len do
      ArrayLatest.plot(value.param, ArrayLatest.fetch_latest(value.param))
    else
      [ArrayHeatmap.heatmap_series(ts, vals)]
      |> ArrayHeatmap.heatmap_option(
        array_len,
        ArrayHeatmap.unit(value.param.datainfo),
        mode,
        name: value.param.name
      )
      |> plot([value], ArrayHeatmap, [resolution])
      |> Map.put(:plot_type, :array_heatmap)
      |> array_gaps(value, mode)
    end
  end

  defp build(StructDType, [value | rest], mode) do
    {vals, ts, resolution} = fetch(value, mode)

    {target_opt, drawn, resolutions} =
      case setpoint(rest) do
        nil ->
          {[], [value], [resolution]}

        target ->
          {t_vals, t_ts, t_res} = fetch(target, mode)
          {[target: {t_ts, t_vals}], [value, target], [resolution, t_res]}
      end

    value.series
    |> StructDType.build_struct_option(ts, vals, value.param.datainfo, mode, target_opt)
    |> plot(drawn, StructDType, resolutions)
  end

  defp build(EnumDType, [value | rest], mode) do
    members = value.param.datainfo["members"] || %{}
    {vals, ts, resolution} = fetch(value, mode)

    case setpoint(rest) do
      nil ->
        [EnumDType.enum_series(value.series, ts, vals, members)]
        |> EnumDType.enum_timeseries_option(members, mode)
        |> plot([value], EnumDType, [resolution])

      target ->
        {t_vals, t_ts, t_res} = fetch(target, mode)

        [
          EnumDType.enum_series(value.series, ts, vals, members, "value"),
          EnumDType.enum_series(target.series, t_ts, t_vals, members, "target")
        ]
        |> EnumDType.enum_timeseries_option(members, mode, ["target", "value"])
        |> plot([value, target], EnumDType, [resolution, t_res])
    end
  end

  defp build(Scalar, [value | _] = lines, mode) do
    fetched = Enum.map(lines, &{&1, fetch(&1, mode)})

    series =
      for {line, {vals, ts, _res}} <- fetched do
        # every setpoint holds its readings (see fetch/2); a module's
        # target is also drawn dashed and muted
        Scalar.scalar_line_series(line.series, ts, vals,
          held: line.setpoint?,
          setpoint: line.series == "target"
        )
      end

    legend_selected = for line <- lines, line.hidden?, into: %{}, do: {line.series, false}

    series
    |> Scalar.timeseries_option(value.param.datainfo["unit"], mode, legend_selected)
    |> plot(lines, Scalar, Enum.map(fetched, fn {_line, {_v, _t, res}} -> res end))
    |> Bands.put(fetched, mode)
    |> Gaps.put(lines, gap_window(mode))
  end

  @doc """
  A custom lines plot (`SecantService.PlotDB.LinesPlot`) of resolved trace
  entries (`SecantService.PlotDB.Traces.resolve/2`): one window per distinct
  parameter, each trace's numbers extracted from it, drawn as number lines on
  one or two y-axes, or on panels stacked vertically (`panels`), with
  recording gaps and, in the data browser, bands on whole number parameters.

  Stacked traces (`stack`) are filled areas on top of each other. ECharts
  stacks the points of a time plot by their position, so a stacked trace
  keeps a point for every reading, without a number where it has none, and
  is never thinned out by sampling; the traces of one stack read the same
  parameter, so their points line up.

  Besides `option` the plot carries `lines` (by series name, as plots do),
  `resolved` (one line per distinct parameter, `%{param:, series:,
  setpoint?:, hidden?:, stacked?:}`, which the window handlers fetch and gaps
  and bands read) and `traces` (parameter name → its trace entries, which
  live readings fan out to, see `SecantService.PlotDB.trace_updates/3`).
  A plot on panels carries `_panels` on its option, the number of panels,
  for `fit_height/2`.
  """
  def build_lines(entries, %{axes: axes} = spec, mode) do
    panels = panels(entries, spec)
    entries = Enum.map(entries, &put_effective_axis(&1, panels))
    entries = drop_mixed_stacks(entries)

    fetch_lines =
      entries
      |> Enum.group_by(& &1.param.name)
      |> Enum.map(fn {_name, [first | _] = group} ->
        %{
          param: first.param,
          series: first.param.name,
          setpoint?: Enum.any?(group, & &1.setpoint?),
          hidden?: false,
          stacked?: Enum.any?(group, &stacked?/1)
        }
      end)

    fetched = Enum.map(fetch_lines, &{&1, fetch(&1, mode)})
    windows = Map.new(fetched, fn {line, window} -> {line.param.name, window} end)
    position = panel_positions(panels)

    series =
      for entry <- entries do
        {vals, ts, _res} = Map.fetch!(windows, entry.param.name)
        {ts, vals} = extract_points(ts, vals, entry)

        entry.series
        |> Scalar.scalar_line_series(ts, vals,
          held: entry.setpoint?,
          setpoint: entry.param.name == "target" and entry.path == [] and entry.index == nil
        )
        |> put_label(entry.label)
        |> put_axis(entry.axis)
        |> put_panel(position, entry)
        |> put_stack(entry)
      end

    legend_selected = for e <- entries, e.hidden?, into: %{}, do: {e.series, false}

    option =
      series
      |> Scalar.timeseries_option(axis_unit(entries, axes, 0), mode, legend_selected)
      |> stacked_from_zero(entries, 0)

    option =
      if panels,
        do: put_panels(option, entries, panels, mode),
        else: put_second_axis(option, entries, axes)

    option
    |> custom_plot(entries, fetch_lines, fetched)
    |> Bands.put(fetched, mode)
    |> Gaps.put(fetch_lines, gap_window(mode))
  end

  # on panels a trace's axis is its panel's only one
  defp put_effective_axis(entry, nil), do: entry
  defp put_effective_axis(entry, _panels), do: %{entry | axis: 0}

  # ECharts stacks the points of a time plot by their position: the traces
  # of one stack line up only when they read the same parameter. A stack
  # (per panel and axis) over several parameters is drawn as plain lines.
  defp drop_mixed_stacks(entries) do
    mixed =
      entries
      |> Enum.filter(&stacked?/1)
      |> Enum.group_by(&stack_key/1, & &1.param.name)
      |> Enum.filter(fn {_key, names} -> length(Enum.uniq(names)) > 1 end)
      |> MapSet.new(fn {key, _names} -> key end)

    Enum.map(entries, fn entry ->
      if stacked?(entry) and MapSet.member?(mixed, stack_key(entry)),
        do: %{entry | stack: nil},
        else: entry
    end)
  end

  defp stack_key(entry), do: "#{entry.panel}:#{entry.axis}:#{entry.stack}"

  defp stacked?(entry), do: Map.get(entry, :stack) != nil

  # a reading without a number where the trace reads gives no point (not a
  # break): a transient error reading doesn't cut the line. A stacked trace
  # keeps it, without a number, so its points stay in line with the others
  # of its stack.
  defp extract_points(ts, vals, entry) do
    keep_nil? = stacked?(entry)

    ts
    |> Enum.zip(vals)
    |> Enum.flat_map(fn {t, v} ->
      case Trace.extract(v, entry.path, entry.index) do
        nil -> if keep_nil?, do: [{t, nil}], else: []
        x -> [{t, x}]
      end
    end)
    |> Enum.unzip()
  end

  defp put_label(series, nil), do: series
  defp put_label(series, label), do: Map.put(series, :_label, label)

  defp put_axis(series, 1), do: Map.put(series, :yAxisIndex, 1)
  defp put_axis(series, _axis), do: series

  # a filled area on the ones before it in its stack (stacks are per panel
  # and axis); never sampled, which would drop different points from each
  # trace, and not in large mode, which draws no areas reliably
  defp put_stack(series, %{stack: stack} = entry) when is_binary(stack) do
    series
    |> Map.delete(:sampling)
    |> Map.merge(%{
      stack: stack_key(entry),
      areaStyle: %{opacity: 0.45},
      lineStyle: %{width: 1},
      large: false,
      _stacked: true
    })
  end

  defp put_stack(series, _entry), do: series

  defp put_panel(series, nil, _entry), do: series

  defp put_panel(series, position, entry) do
    i = Map.fetch!(position, entry.panel)
    Map.merge(series, %{xAxisIndex: i, yAxisIndex: i})
  end

  # An axis with a stack includes 0 (`scale` would cut off the lowest
  # area); a least or greatest value the spec sets still wins.
  defp stacked_from_zero(%{yAxis: axis} = option, entries, index) when is_map(axis),
    do: %{option | yAxis: from_zero(axis, entries, &(&1.axis == index))}

  defp from_zero(axis, entries, on_axis?) do
    if Enum.any?(entries, &(on_axis?.(&1) and stacked?(&1))),
      do: Map.put(axis, :scale, false),
      else: axis
  end

  # The panels drawn, in order: `{panel index, its spec}` for each panel
  # with a trace, or nil for a plot on one panel.
  defp panels(entries, spec) do
    specs = panel_specs(spec)

    if specs == [] do
      nil
    else
      entries
      |> Enum.map(& &1.panel)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(&{&1, panel_spec(Enum.at(specs, &1))})
    end
  end

  defp panel_specs(%{panels: specs}) when is_list(specs), do: specs
  defp panel_specs(_spec), do: []

  defp panel_spec(%{} = spec), do: spec
  defp panel_spec(_spec), do: %{}

  defp panel_positions(nil), do: nil

  defp panel_positions(panels),
    do: panels |> Enum.with_index() |> Map.new(fn {{panel, _}, i} -> {panel, i} end)

  # an axis's label: the plot's name and unit for it, else the unit of its
  # first trace
  defp axis_unit(entries, axes, index) do
    spec = Enum.at(axes || [], index) || %{}
    axis_label(spec, Enum.find_value(entries, &(&1.axis == index && &1.unit)))
  end

  defp axis_label(spec, first_unit) do
    name = text(spec[:name])
    unit = text(spec[:unit]) || first_unit

    case {name, unit} do
      {nil, unit} -> unit
      {name, nil} -> name
      {name, unit} -> "#{name} (#{unit})"
    end
  end

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil

  # One grid, time axis and y-axis per panel, the time axes zoomed and moved
  # together; only the lowest panel labels its time axis.
  defp put_panels(option, entries, panels, mode) do
    n = length(panels)

    x_axes =
      for i <- 0..(n - 1) do
        axis = option.xAxis |> Map.put(:gridIndex, i) |> shared_extent(option.series, mode)

        if i < n - 1,
          do: Map.merge(axis, %{axisLabel: %{show: false}, axisTick: %{show: false}}),
          else: axis
      end

    y_axes =
      for {{panel, spec}, i} <- Enum.with_index(panels) do
        first_unit = Enum.find_value(entries, &(&1.panel == panel && &1.unit))

        option.yAxis
        |> Map.merge(%{gridIndex: i, name: axis_label(spec, first_unit) || ""})
        |> Map.put(:scale, true)
        |> put_limit(:min, spec[:min])
        |> put_limit(:max, spec[:max])
        |> from_zero(entries, &(&1.panel == panel))
      end

    option =
      option
      |> Map.merge(%{
        xAxis: x_axes,
        yAxis: y_axes,
        grid: panel_grids(n, @panel_height),
        axisPointer: %{link: [%{xAxisIndex: "all"}]},
        _panels: n
      })

    if mode == :historical, do: Builders.history_zoom(option, x_axes: n), else: option
  end

  # Every panel's time axis spans the readings of all of them: ECharts would
  # fit each to its own, and zoom them apart. A live plot's axes have their
  # range already (the chart keeps "all" in line itself).
  defp shared_extent(axis, series, :historical) do
    times =
      Enum.flat_map(series, fn s ->
        case s.data do
          [] -> []
          [[first | _] | _] = data -> [first, data |> List.last() |> hd()]
        end
      end)

    case times do
      [] -> axis
      times -> Map.merge(axis, %{min: Enum.min(times), max: Enum.max(times)})
    end
  end

  defp shared_extent(axis, _series, _mode), do: axis

  defp put_limit(axis, _key, nil), do: axis
  defp put_limit(axis, key, value) when is_number(value), do: Map.put(axis, key, value)
  defp put_limit(axis, _key, _value), do: axis

  # Panels in pixels: the legend and the first axis name above the first
  # panel, an axis name between panels, the time axis under the last.
  defp panel_grids(n, height) do
    {top, gap, bottom} = {44, 32, 40}
    row = max((height - top - bottom - (n - 1) * gap) / n, 24)

    for i <- 0..(n - 1) do
      %{top: round(top + i * (row + gap)), height: round(row), left: 60, right: 24}
    end
  end

  @doc "The least height of a chart of `plot`: room for each of its panels."
  def min_height(%{option: %{_panels: n}}) when is_integer(n), do: 90 * n + 80
  def min_height(_plot), do: 0

  @doc """
  Lays a plot on panels out for a chart `height` pixels high, so the axis
  names and the time axis keep their room on short and tall charts alike.
  Other plots are returned as they are.
  """
  def fit_height(%{option: %{_panels: n} = option} = plot, height)
      when is_integer(n) and is_number(height) do
    %{plot | option: %{option | grid: panel_grids(n, height)}}
  end

  def fit_height(plot, _height), do: plot

  defp put_second_axis(option, entries, axes) do
    if Enum.any?(entries, &(&1.axis == 1)) do
      right = %{
        type: "value",
        name: axis_unit(entries, axes, 1) || "",
        nameLocation: "end",
        nameGap: 12,
        nameTextStyle: %{align: "right"},
        position: "right",
        scale: true,
        splitLine: %{show: false}
      }

      right = from_zero(right, entries, &(&1.axis == 1))

      # the right axis's name sits in the top right corner, where the zoom
      # tools are: the plot starts lower, so both axis names clear them
      option
      |> Map.update!(:yAxis, &[&1, right])
      |> Map.update!(:grid, &(&1 |> Map.put(:right, 64) |> Map.put(:top, 64)))
    else
      option
    end
  end

  defp custom_plot(option, entries, fetch_lines, fetched) do
    %{
      plottable: true,
      option: option,
      lines: Map.new(entries, &{&1.series, %{series: &1.series, dtype: Scalar}}),
      resolved: fetch_lines,
      traces: Enum.group_by(entries, & &1.param.name)
    }
    |> put_loaded(fetch_lines, Enum.map(fetched, fn {_line, {_v, _t, res}} -> res end))
  end

  # what the load of the lines found out, for the chart and later zooms
  defp put_loaded(plot, lines, resolutions) do
    plot |> Builders.put_resolution(resolutions) |> Builders.put_starts(lines, resolutions)
  end

  # a numeric array gets its session's gaps, unless it is a setpoint (held
  # from before the window, see `fetch/2`)
  defp array_gaps(plot, %{setpoint?: true}, _mode), do: plot
  defp array_gaps(plot, value, mode), do: Gaps.put(plot, [value], gap_window(mode))

  # what the first load covers, for its gaps (`SecantService.PlotDB.Gaps`):
  # a historical plot all of its session, a live one its range
  defp gap_window(:historical), do: {:historical, nil, nil}

  defp gap_window(mode) do
    {from_ms, _to_ms, _buttons, _active} = Builders.default_live_range_ms()
    {mode, from_ms, nil}
  end

  defp plot(option, lines, dtype, resolutions) do
    %{
      plottable: true,
      option: option,
      lines: Map.new(lines, &{&1.param.name, %{series: &1.series, dtype: dtype}})
    }
    |> put_loaded(lines, resolutions)
  end

  defp setpoint(lines), do: Enum.find(lines, & &1.setpoint?)

  # A setpoint is only recorded when it changes: its readings are held from
  # before the window (see `Builders.fetch_held_param_window/2`).
  defp fetch(%{setpoint?: true, param: param}, mode),
    do: Builders.fetch_held_param_window(param, mode)

  defp fetch(line, mode),
    do: Builders.fetch_param_window(line.param, mode, envelope: Bands.on_load?(line, mode))
end
