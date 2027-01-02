defmodule SecantService.PlotDB.DTypes.Struct do
  @moduledoc """
  Plots a struct as one panel per plottable member, above each other, each drawn
  by the module for its type.
  """

  @behaviour SecantService.PlotDB.DTypePlot

  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.DTypePlot
  alias SecantService.PlotDB.DTypes.ArrayHeatmap
  alias SecantService.PlotDB.DTypes.Enum, as: EnumDType
  alias SecantService.PlotDB.History.Field
  alias SecantService.ValuePath

  @impl true
  def supported_type?(%{"type" => "struct", "members" => members} = datainfo)
      when is_map(members),
      do: plottable_members(datainfo) != []

  def supported_type?(_), do: false

  @impl true
  def build_series(name, ts, vals, datainfo) do
    plottable_members(datainfo)
    |> Enum.flat_map(fn {member, sub_datainfo} ->
      dtype_mod = DTypePlot.for_datainfo(sub_datainfo)
      member_vals = Enum.map(vals, fn v -> if is_map(v), do: Map.get(v, member), else: nil end)
      dtype_mod.build_series("#{name}.#{member}", ts, member_vals, sub_datainfo)
    end)
  end

  @impl true
  def series_updates(option, datapoints, series_name) do
    member_dtype_map = Map.get(option, :_structMembers, %{})
    member_series_indices = Map.get(option, :_memberSeriesIndices, %{})
    members = Map.keys(member_dtype_map)

    member_datapoints_map =
      Enum.reduce(datapoints, Map.new(members, &{&1, []}), fn {struct_val, ts}, acc ->
        Enum.reduce(members, acc, fn member, acc ->
          v =
            case ValuePath.fetch_member(struct_val, member) do
              {:ok, val} -> val
              :error -> nil
            end

          Map.update!(acc, member, &[{v, ts} | &1])
        end)
      end)

    Enum.flat_map(member_dtype_map, fn {member, dtype_mod} ->
      member_series_name = "#{series_name}.#{member}"
      member_datapoints = member_datapoints_map |> Map.get(member, []) |> Enum.reverse()
      updates = dtype_mod.series_updates(option, member_datapoints, member_series_name)

      if dtype_mod == ArrayHeatmap do
        # by name: a drivable's value and target each have a heatmap
        base_idx = Map.get(member_series_indices, member_series_name, 0)
        Enum.map(updates, fn u -> %{u | seriesIndex: base_idx + Map.get(u, :seriesIndex, 0)} end)
      else
        updates
      end
    end)
  end

  @doc "The pixels a plot of `members` rows needs at least."
  def min_height(members), do: members * 80

  @doc """
  Fits a struct plot's panels, titles and colour scales to the chart height in
  pixels, so that titles, gaps and the time axis keep their size. Other plots are
  returned as they are.
  """
  def fit_height(%{option: %{_structMembers: members, grid: grids} = opt} = plot, height)
      when is_map(members) and is_list(grids) and is_number(height) do
    n = max(length(grids), 1)
    l = layout(n, height, Map.has_key?(opt, :legend))
    pct = fn v -> "#{Float.round(v, 2)}%" end
    row_top = fn i -> l.top + i * (l.row + l.gap) end

    grid =
      grids
      |> Enum.with_index()
      |> Enum.map(fn {g, i} ->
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
              # the bar and its end handles fill the panel
              Map.merge(vm, %{top: pct.(row_top.(i)), itemHeight: max(round(l.row_px - 12), 16)})
            end)

          %{opt | visualMap: vms}

        _ ->
          opt
      end

    %{plot | option: opt}
  end

  def fit_height(plot, _height), do: plot

  # In percent of the chart height, from fixed pixel sizes.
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
  The option of a struct parameter, with the setpoint in `opts[:target]` as
  `{timestamps, values}`. `_structMembers` maps the members drawn to the modules
  that plot them, for `series_updates/3`.
  """
  def build_struct_option(param_name, ts, vals, datainfo, mode, opts \\ []) do
    target = Keyword.get(opts, :target)
    members = plottable_members(datainfo)
    n = max(length(members), 1)
    last_idx = n - 1

    has_legend =
      Enum.any?(members, fn {_member, di} ->
        di["type"] != "enum" and DTypePlot.for_datainfo(di) != ArrayHeatmap
      end)

    # positions for the time until fit_height/2 knows the real height
    %{band: title_band, top: top_offset, gap: gap, row: row_height} =
      layout(n, max(min_height(n), 240), has_legend)

    row_h = row_height + gap

    titles =
      members
      |> Enum.with_index()
      |> Enum.map(fn {{member, sub_datainfo}, idx} ->
        top_pct = top_offset + idx * row_h
        title_top = max(0.0, top_pct - title_band)
        unit = Map.get(sub_datainfo, "unit")
        text = if unit && unit != "", do: "#{member} (#{unit})", else: member

        # with a setpoint, value and target share each heatmap cell; `_linesText`
        # is the title when they are drawn as lines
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
      member_dtypes: [],
      enum_series_y: %{},
      enum_members: %{},
      series_count: 0,
      visual_maps: [],
      legend_names: [],
      member_series_indices: %{},
      scalar_color_idx: 0
    }

    acc =
      members
      |> Enum.with_index()
      |> Enum.reduce(init, &accumulate_member(&1, &2, ctx))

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
        _structMembers: Map.new(Enum.reverse(acc.member_dtypes)),
        _memberSeriesIndices: acc.member_series_indices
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

  defp accumulate_member({{member, sub_datainfo}, idx}, acc, ctx) do
    dtype_mod = DTypePlot.for_datainfo(sub_datainfo)
    is_enum = sub_datainfo["type"] == "enum"
    val_series_name = "#{ctx.param_name}.#{member}"
    top = "#{Float.round(ctx.top_offset + idx * ctx.row_h, 1)}%"

    {member_series, y_type_opts, new_esy, new_em} =
      build_member_series(member, sub_datainfo, dtype_mod, is_enum, val_series_name, ctx)

    indexed = Enum.map(member_series, &Map.merge(&1, %{xAxisIndex: idx, yAxisIndex: idx}))
    count = length(indexed)

    {final_series, new_legend, new_sci} =
      colorize_member_series(indexed, dtype_mod, is_enum, acc.legend_names, acc.scalar_color_idx)

    fsi =
      indexed
      |> Enum.with_index(acc.series_count)
      |> Enum.reduce(acc.member_series_indices, fn {s, i}, map -> Map.put(map, s[:name], i) end)

    %{
      acc
      | grids: [member_grid(top, ctx.row_height) | acc.grids],
        x_axes: [member_x_axis(idx, ctx.last_idx) | acc.x_axes],
        y_axes: [member_y_axis(y_type_opts, idx, sub_datainfo, dtype_mod, is_enum) | acc.y_axes],
        series: acc.series ++ final_series,
        member_dtypes: [{member, dtype_mod} | acc.member_dtypes],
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
        member_series_indices: fsi,
        scalar_color_idx: new_sci
    }
  end

  defp build_member_series(member, sub_datainfo, _dtype_mod, true, val_series_name, %{
         ts: ts,
         vals: vals,
         target: {t_ts, t_vals}
       }) do
    members = sub_datainfo["members"] || %{}
    member_vals = extract_member(vals, member)
    t_member_vals = extract_member(t_vals, member)

    v_s = EnumDType.enum_series(val_series_name, ts, member_vals, members, "value")
    t_s = EnumDType.enum_series("target.#{member}", t_ts, t_member_vals, members, "target")

    y_opts = %{
      type: "category",
      data: ["target", "value"],
      axisTick: %{show: false},
      axisLine: %{show: false}
    }

    info = EnumDType.enum_int_to_info(members)

    {[v_s, t_s], y_opts, %{val_series_name => "value", "target.#{member}" => "target"},
     %{val_series_name => info, "target.#{member}" => info}}
  end

  defp build_member_series(member, sub_datainfo, dtype_mod, is_enum, val_series_name, ctx) do
    member_vals = extract_member(ctx.vals, member)
    raw = dtype_mod.build_series(val_series_name, ctx.ts, member_vals, sub_datainfo)

    em =
      if is_enum,
        do: %{val_series_name => EnumDType.enum_int_to_info(sub_datainfo["members"] || %{})},
        else: %{}

    extra =
      case ctx.target do
        {t_ts, t_vals} ->
          dtype_mod.build_series(
            "target.#{member}",
            t_ts,
            extract_member(t_vals, member),
            sub_datainfo
          )

        nil ->
          []
      end

    if dtype_mod == ArrayHeatmap do
      array_len =
        max(
          Field.declared_length(sub_datainfo, max: Field.max_drawn_length()) || 0,
          ArrayHeatmap.max_len(member_vals)
        )

      y_opts = ArrayHeatmap.index_axis(array_len) |> Map.drop([:name, :nameGap])
      {array_series(raw, extra, val_series_name, "target.#{member}", array_len), y_opts, %{}, em}
    else
      y_opts =
        if is_enum,
          do: %{type: "value", axisLabel: %{show: false}, splitLine: %{show: false}},
          else: %{type: "value", splitNumber: 3, axisLabel: %{hideOverlap: true}}

      {raw ++ extra, y_opts, %{}, em}
    end
  end

  defp extract_member(vals, member),
    do: Enum.map(vals, fn v -> if is_map(v), do: Map.get(v, member), else: nil end)

  defp member_grid(top, row_height) do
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

  defp member_x_axis(idx, last_idx) when idx == last_idx, do: %{gridIndex: idx, type: "time"}

  defp member_x_axis(idx, _last_idx),
    do: %{gridIndex: idx, type: "time", axisLabel: %{show: false}, axisTick: %{show: false}}

  defp member_y_axis(y_type_opts, idx, sub_datainfo, dtype_mod, is_enum) do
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

  defp colorize_member_series(indexed, dtype_mod, is_enum, legend_names, sci)
       when dtype_mod == ArrayHeatmap or is_enum do
    {indexed, legend_names, sci}
  end

  # slots of the chart palette, given here so that the heatmap series, coloured by their
  # visualMap, take none
  defp colorize_member_series(indexed, _dtype_mod, false, legend_names, sci) do
    colored =
      indexed
      |> Enum.with_index(sci)
      |> Enum.map(fn {s, ci} -> Map.put(s, :_paletteSlot, ci) end)

    {colored, legend_names ++ Enum.map(indexed, & &1.name), sci + length(indexed)}
  end

  defp maybe_put(map, _key, value) when value in [nil, false], do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Named like the other series, so that updates find them.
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

  # ECharts would assume 0 … 100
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

  # A nested struct is not drawn: its members would need panels of their own.
  defp plottable_members(datainfo) do
    members = datainfo["members"] || %{}

    members
    |> Enum.filter(fn {_name, sub} ->
      sub["type"] != "struct" and DTypePlot.for_datainfo(sub) != nil
    end)
    |> Enum.sort_by(fn {name, _} -> name end)
  end
end
