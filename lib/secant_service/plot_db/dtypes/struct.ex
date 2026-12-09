defmodule SecantService.PlotDB.DTypes.Struct do
  @moduledoc """
  Plots a struct as one panel per plottable member, each drawn by the module
  for its type.
  """

  @behaviour SecantService.PlotDB.DTypePlot

  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.DTypePlot
  alias SecantService.PlotDB.DTypes.ArrayHeatmap
  alias SecantService.PlotDB.DTypes.Enum, as: EnumDType
  alias SecantService.PlotDB.History.Channels
  alias SecantService.ValuePath

  @impl true
  def supported_type?(%{"type" => "struct", "members" => members} = datainfo)
      when is_map(members),
      do: plottable_fields(datainfo) != []

  def supported_type?(_), do: false

  @impl true
  def build_series(name, ts, vals, datainfo) do
    plottable_fields(datainfo)
    |> Enum.flat_map(fn {field, sub_datainfo} ->
      dtype_mod = DTypePlot.for_datainfo(sub_datainfo)
      field_vals = Enum.map(vals, fn v -> if is_map(v), do: Map.get(v, field), else: nil end)
      dtype_mod.build_series("#{name}.#{field}", ts, field_vals, sub_datainfo)
    end)
  end

  @impl true
  def series_updates(option, datapoints, series_name) do
    field_dtype_map = Map.get(option, :_structFields, %{})
    field_series_indices = Map.get(option, :_fieldSeriesIndices, %{})
    fields = Map.keys(field_dtype_map)

    # Single pass over datapoints: build all per-field lists simultaneously.
    field_datapoints_map =
      Enum.reduce(datapoints, Map.new(fields, &{&1, []}), fn {struct_val, ts}, acc ->
        Enum.reduce(fields, acc, fn field, acc ->
          v =
            case ValuePath.fetch_member(struct_val, field) do
              {:ok, val} -> val
              :error -> nil
            end

          Map.update!(acc, field, &[{v, ts} | &1])
        end)
      end)

    Enum.flat_map(field_dtype_map, fn {field, dtype_mod} ->
      field_series_name = "#{series_name}.#{field}"
      field_datapoints = field_datapoints_map |> Map.get(field, []) |> Enum.reverse()
      updates = dtype_mod.series_updates(option, field_datapoints, field_series_name)

      if dtype_mod == ArrayHeatmap do
        # by series name: a drivable's value and target each have a heatmap
        base_idx = Map.get(field_series_indices, field_series_name, 0)
        Enum.map(updates, fn u -> %{u | seriesIndex: base_idx + Map.get(u, :seriesIndex, 0)} end)
      else
        updates
      end
    end)
  end

  # The chart palette of the other plots (CHART_PALETTE in app.js), given to
  # scalar series explicitly so that heatmap series (which use visualMap)
  # don't take palette slots.
  @palette [
    "#009ee0",
    "#8b5cf6",
    "#f59e0b",
    "#10b981",
    "#f43f5e",
    "#a3a3a8",
    "#ec4899",
    "#84cc16"
  ]

  @doc """
  Re-fit a struct plot's sub-grids, titles and colour scales to the real chart
  height in pixels, so title bands, gaps and the time axis keep their size on
  short (dashboard) and tall (history page) charts alike.
  """
  def fit_height(%{option: %{_structFields: fields, grid: grids} = opt} = plot, height)
      when is_map(fields) and is_list(grids) and is_number(height) do
    n = max(length(grids), 1)
    l = layout(n, height, Map.has_key?(opt, :legend))
    pct = fn v -> "#{Float.round(v, 2)}%" end
    row_top = fn i -> l.top + i * (l.row + l.gap) end

    grid =
      grids
      |> Enum.with_index()
      |> Enum.map(fn {g, i} ->
        # labels sit outside the grid (shared gutter), in the reserved band below
        h = l.row
        %{g | top: pct.(row_top.(i)), height: pct.(h)}
      end)

    title =
      opt.title
      |> Enum.with_index()
      |> Enum.map(fn {t, i} -> %{t | top: pct.(max(0.0, row_top.(i) - l.band))} end)

    opt = %{opt | grid: grid, title: title}

    opt =
      case opt do
        %{visualMap: vms} when is_list(vms) ->
          vms =
            Enum.map(vms, fn vm ->
              i = Map.get(vm, :_row, 0)
              # bar plus its end handles fill the sub-grid
              Map.merge(vm, %{top: pct.(row_top.(i)), itemHeight: max(round(l.row_px - 12), 16)})
            end)

          %{opt | visualMap: vms}

        _ ->
          opt
      end

    %{plot | option: opt}
  end

  def fit_height(plot, _height), do: plot

  # Sub-grid layout in percent of the chart height, from fixed pixel sizes:
  # a title band above every grid, a gap between grids, room for the time
  # axis under the last one and, if needed, a legend row at the bottom.
  defp layout(n, height, has_legend) do
    h = height * 1.0
    band = 24
    top = band + 4
    gap = band + 8
    x_reserve = 24
    legend = if has_legend, do: 26, else: 0
    row_px = max((h - top - x_reserve - legend - (n - 1) * gap - 4) / n, 12.0)
    to_pct = fn px -> px / h * 100.0 end

    %{
      band: to_pct.(band),
      top: to_pct.(top),
      gap: to_pct.(gap),
      row: to_pct.(row_px),
      x_reserve: to_pct.(x_reserve),
      row_px: row_px
    }
  end

  @doc """
  Build a complete multi-grid ECharts option for a struct-typed parameter.

  One grid row per plottable field, stacked vertically. The option includes
  `_structFields` — an ordered list of `{field_name, dtype_module}` pairs used
  by `series_updates/3` to decompose live struct updates back to per-field series.
  """
  def build_struct_option(param_name, ts, vals, datainfo, mode, opts \\ []) do
    target = Keyword.get(opts, :target)
    fields = plottable_fields(datainfo)
    n = max(length(fields), 1)
    last_idx = n - 1

    # scalar sub-fields get a legend; it takes its own band under the x axis
    has_legend =
      Enum.any?(fields, fn {_field, di} ->
        di["type"] != "enum" and DTypePlot.for_datainfo(di) != ArrayHeatmap
      end)

    # Built for the usual chart height (HistoryDB.chart_height/2); fit_height/2
    # redoes the positions once the real height is known.
    %{band: title_band, top: top_offset, gap: gap, row: row_height} =
      layout(n, max(n * 80, 240), has_legend)

    row_h = row_height + gap

    titles =
      fields
      |> Enum.with_index()
      |> Enum.map(fn {{field, sub_datainfo}, idx} ->
        top_pct = top_offset + idx * row_h
        title_top = max(0.0, top_pct - title_band)
        unit = Map.get(sub_datainfo, "unit")
        text = if unit && unit != "", do: "#{field} (#{unit})", else: field

        # an array with a setpoint: value and target share each heatmap
        # cell; as lines (`_linesText`), the target is dashed
        {text, lines_text} =
          if target && DTypePlot.for_datainfo(sub_datainfo) == ArrayHeatmap,
            do: {"#{text}  ·  upper half value, lower half target", "#{text}  ·  target dashed"},
            else: {text, nil}

        %{
          text: text,
          _linesText: lines_text,
          top: "#{Float.round(title_top, 1)}%",
          left: 91,
          padding: [2, 5],
          textStyle: %{fontSize: 12, fontWeight: 600}
        }
      end)

    ctx = %{
      param_name: param_name,
      ts: ts,
      vals: vals,
      target: target,
      last_idx: last_idx,
      top_offset: top_offset,
      row_h: row_h,
      row_height: row_height
    }

    init = %{
      grids: [],
      x_axes: [],
      y_axes: [],
      series: [],
      field_dtypes: [],
      enum_series_y: %{},
      enum_members: %{},
      series_count: 0,
      visual_maps: [],
      legend_names: [],
      field_series_indices: %{},
      scalar_color_idx: 0
    }

    acc =
      fields
      |> Enum.with_index()
      |> Enum.reduce(init, &accumulate_field(&1, &2, ctx))

    legend =
      case acc.legend_names do
        [] ->
          nil

        names ->
          right = if acc.visual_maps != [], do: 100, else: 16
          %{data: names, type: "scroll", orient: "horizontal", bottom: 0, left: 16, right: right}
      end

    grids =
      acc.grids
      |> Enum.reverse()
      |> then(fn gs ->
        if acc.visual_maps == [], do: Enum.map(gs, &Map.put(&1, :right, 32)), else: gs
      end)

    option =
      %{
        backgroundColor: "transparent",
        animation: false,
        axisPointer: %{link: [%{xAxisIndex: "all"}], label: %{backgroundColor: "#6a7985"}},
        title: titles,
        grid: grids,
        xAxis: Enum.reverse(acc.x_axes),
        yAxis: Enum.reverse(acc.y_axes),
        series: acc.series,
        _structFields: Map.new(Enum.reverse(acc.field_dtypes)),
        _fieldSeriesIndices: acc.field_series_indices
      }
      |> maybe_put(:legend, legend)
      |> maybe_put(:visualMap, acc.visual_maps != [] && Enum.reverse(acc.visual_maps))
      |> maybe_put(:_enumSeriesY, map_size(acc.enum_series_y) > 0 && acc.enum_series_y)
      |> maybe_put(:_enumMembers, map_size(acc.enum_members) > 0 && acc.enum_members)

    if mode == :live do
      {x_min, x_max, buttons, active} = Builders.default_live_range_ms()
      live_x_axes = Enum.map(option.xAxis, &Map.merge(&1, %{min: x_min, max: x_max}))

      option
      |> Map.put(:xAxis, live_x_axes)
      |> Map.put(:_rangeButtons, buttons)
      |> Map.put(:_activeButton, active)
    else
      Builders.history_zoom(option, x_axes: length(option.xAxis), keep_outside: true)
    end
  end

  defp accumulate_field({{field, sub_datainfo}, idx}, acc, ctx) do
    dtype_mod = DTypePlot.for_datainfo(sub_datainfo)
    is_enum = sub_datainfo["type"] == "enum"
    val_series_name = "#{ctx.param_name}.#{field}"
    top = "#{Float.round(ctx.top_offset + idx * ctx.row_h, 1)}%"

    {field_series, y_type_opts, new_esy, new_em} =
      build_field_series(field, sub_datainfo, dtype_mod, is_enum, val_series_name, ctx)

    indexed = Enum.map(field_series, &Map.merge(&1, %{xAxisIndex: idx, yAxisIndex: idx}))
    count = length(indexed)

    {final_series, new_legend, new_sci} =
      colorize_field_series(indexed, dtype_mod, is_enum, acc.legend_names, acc.scalar_color_idx)

    fsi =
      indexed
      |> Enum.with_index(acc.series_count)
      |> Enum.reduce(acc.field_series_indices, fn {s, i}, map -> Map.put(map, s[:name], i) end)

    %{
      acc
      | grids: [field_grid(top, ctx.row_height) | acc.grids],
        x_axes: [field_x_axis(idx, ctx.last_idx) | acc.x_axes],
        y_axes: [field_y_axis(y_type_opts, idx, sub_datainfo, dtype_mod, is_enum) | acc.y_axes],
        series: acc.series ++ final_series,
        field_dtypes: [{field, dtype_mod} | acc.field_dtypes],
        enum_series_y: Map.merge(acc.enum_series_y, new_esy),
        enum_members: Map.merge(acc.enum_members, new_em),
        series_count: acc.series_count + count,
        visual_maps:
          maybe_add_visual_map(
            acc.visual_maps,
            dtype_mod,
            acc.series_count,
            count,
            indexed,
            top,
            ctx.row_height,
            idx
          ),
        legend_names: new_legend,
        field_series_indices: fsi,
        scalar_color_idx: new_sci
    }
  end

  defp build_field_series(field, sub_datainfo, _dtype_mod, true, val_series_name, %{
         ts: ts,
         vals: vals,
         target: {t_ts, t_vals}
       }) do
    members = sub_datainfo["members"] || %{}
    field_vals = extract_field(vals, field)
    t_field_vals = extract_field(t_vals, field)

    v_s = EnumDType.enum_series(val_series_name, ts, field_vals, members, "value")
    t_s = EnumDType.enum_series("target.#{field}", t_ts, t_field_vals, members, "target")

    y_opts = %{
      type: "category",
      data: ["target", "value"],
      axisTick: %{show: false},
      axisLine: %{show: false}
    }

    info = EnumDType.enum_int_to_info(members)

    {[v_s, t_s], y_opts, %{val_series_name => "value", "target.#{field}" => "target"},
     %{val_series_name => info, "target.#{field}" => info}}
  end

  defp build_field_series(field, sub_datainfo, dtype_mod, is_enum, val_series_name, ctx) do
    field_vals = extract_field(ctx.vals, field)
    raw = dtype_mod.build_series(val_series_name, ctx.ts, field_vals, sub_datainfo)

    em =
      if is_enum,
        do: %{val_series_name => EnumDType.enum_int_to_info(sub_datainfo["members"] || %{})},
        else: %{}

    extra =
      case ctx.target do
        {t_ts, t_vals} ->
          dtype_mod.build_series(
            "target.#{field}",
            t_ts,
            extract_field(t_vals, field),
            sub_datainfo
          )

        nil ->
          []
      end

    if dtype_mod == ArrayHeatmap do
      array_len =
        max(
          Channels.declared_length(sub_datainfo, max: Channels.max_drawn_length()) || 0,
          ArrayHeatmap.max_len(field_vals)
        )

      y_opts = ArrayHeatmap.index_axis(array_len) |> Map.drop([:name, :nameGap])
      {array_series(raw, extra, val_series_name, "target.#{field}", array_len), y_opts, %{}, em}
    else
      y_opts =
        if is_enum,
          do: %{type: "value", axisLabel: %{show: false}, splitLine: %{show: false}},
          else: %{type: "value", splitNumber: 3, axisLabel: %{hideOverlap: true}}

      {raw ++ extra, y_opts, %{}, em}
    end
  end

  defp extract_field(vals, field),
    do: Enum.map(vals, fn v -> if is_map(v), do: Map.get(v, field), else: nil end)

  defp field_grid(top, row_height) do
    %{
      show: true,
      left: 96,
      right: 90,
      top: top,
      height: "#{Float.round(row_height, 1)}%",
      containLabel: false,
      borderWidth: 0
    }
  end

  defp field_x_axis(idx, last_idx) when idx == last_idx, do: %{gridIndex: idx, type: "time"}

  defp field_x_axis(idx, _last_idx),
    do: %{gridIndex: idx, type: "time", axisLabel: %{show: false}, axisTick: %{show: false}}

  defp field_y_axis(y_type_opts, idx, sub_datainfo, dtype_mod, is_enum) do
    unit = Map.get(sub_datainfo, "unit")

    if not is_enum and dtype_mod != ArrayHeatmap and unit not in [nil, ""] do
      Map.merge(y_type_opts, %{
        gridIndex: idx,
        name: unit,
        nameLocation: "middle",
        nameRotate: 90,
        nameGap: 56
      })
    else
      Map.put(y_type_opts, :gridIndex, idx)
    end
  end

  defp maybe_add_visual_map(vms, ArrayHeatmap, sc, count, indexed, top, row_height, idx) do
    vm_indices = if count == 1, do: sc, else: Enum.to_list(sc..(sc + count - 1))

    vm =
      ArrayHeatmap.heatmap_visual_map(vm_indices, top, "#{Float.round(row_height, 1)}%")
      |> Map.merge(heat_range(indexed))
      |> Map.put(:_row, idx)

    [vm | vms]
  end

  defp maybe_add_visual_map(vms, _dtype_mod, _sc, _count, _indexed, _top, _row_height, _idx),
    do: vms

  defp colorize_field_series(indexed, dtype_mod, is_enum, legend_names, sci)
       when dtype_mod == ArrayHeatmap or is_enum do
    {indexed, legend_names, sci}
  end

  defp colorize_field_series(indexed, _dtype_mod, false, legend_names, sci) do
    colored =
      indexed
      |> Enum.with_index(sci)
      |> Enum.map(fn {s, ci} ->
        Map.put(s, :itemStyle, %{color: Enum.at(@palette, rem(ci, length(@palette)))})
      end)

    {colored, legend_names ++ Enum.map(indexed, & &1.name), sci + length(indexed)}
  end

  defp maybe_put(map, _key, value) when value in [nil, false], do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # ---------------------------------------------------------------------------

  # The heatmap series of an array field, named like the other series so
  # updates find them, with their element count for the lines view. With a
  # setpoint, value and target share each cell: value in the upper half,
  # target in the lower one (see `_arrayHeat` in app.js).
  defp array_series(value, [], value_name, _target_name, len),
    do: Enum.map(value, &Map.merge(&1, %{name: value_name, _arrayLen: len}))

  defp array_series(value, target, value_name, target_name, len) do
    Enum.map(value, &Map.merge(&1, %{name: value_name, _arrayLen: len, _heatHalf: "upper"})) ++
      Enum.map(
        target,
        &Map.merge(&1, %{
          name: target_name,
          _arrayLen: len,
          _heatHalf: "lower",
          _targetArray: true
        })
      )
  end

  # colour scale of a heatmap row: the range of its values (ECharts would
  # otherwise assume 0 … 100)
  defp heat_range(series) do
    values = for %{data: data} <- series, [_, _, v] <- data, is_number(v), do: v

    case values do
      [] ->
        %{}

      _ ->
        {lo, hi} = Enum.min_max(values)
        %{min: lo, max: if(hi == lo, do: lo + 1, else: hi)}
    end
  end

  # The fields drawn, by name: numbers, enums and numeric arrays. A nested
  # struct is not drawn (its fields would need rows of their own).
  defp plottable_fields(datainfo) do
    members = datainfo["members"] || %{}

    members
    |> Enum.filter(fn {_name, sub} ->
      sub["type"] != "struct" and DTypePlot.for_datainfo(sub) != nil
    end)
    |> Enum.sort_by(fn {name, _} -> name end)
  end
end
