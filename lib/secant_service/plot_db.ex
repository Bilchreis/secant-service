defmodule SecantService.PlotDB do
  @moduledoc """
  Plots of parameters and modules: which lines a plot draws, building it, and
  turning later readings into updates of its series.
  """

  import SecantService.Util, only: [is_number_type: 1]

  alias SecantService.AcquisitionData
  alias SecantService.PlotDB.ArrayPlot
  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.Calibration
  alias SecantService.PlotDB.DTypes.ArrayHeatmap
  alias SecantService.PlotDB.DTypes.ArrayLatest
  alias SecantService.PlotDB.DTypes.Scalar
  alias SecantService.PlotDB.DTypes.Struct, as: StructDType
  alias SecantService.PlotDB.History
  alias SecantService.PlotDB.LinesPlot
  alias SecantService.PlotDB.TimePlot
  alias SecantService.PlotDB.Trace
  alias SecantService.PlotDB.Traces
  alias SecantService.Util

  alias SecantService.SecNodes.Module
  alias SecantService.SecNodes.Parameter

  @value %{name: "value", setpoint?: false, hidden?: false}
  @target %{name: "target", setpoint?: true, hidden?: false}

  @readable [@value]

  @class_lines %{
    readable: @readable,
    acquisition: @readable,
    acquisition_channel: @readable,
    acquisition_controller: @readable,
    drivable: [@value, @target],
    calibratable: [
      @value,
      @target,
      %{name: "_value_uncalibrated", setpoint?: false, hidden?: true},
      %{name: "_target_calibrated", setpoint?: true, hidden?: true}
    ]
  }

  @setpoints ~w(target _target_calibrated)

  @doc """
  The lines a plot of `secop_obj` draws, value first, as
  `%{param:, series:, setpoint?:, hidden?:}`. A parameter plotted on its own
  is the series `"value"`; a module's lines follow from its interface class.
  Empty when nothing is plotted.
  """
  def lines(%Parameter{} = param) do
    if History.thinnable?(param),
      do: [%{param: param, series: "value", setpoint?: param.name in @setpoints, hidden?: false}],
      else: []
  end

  def lines(%Module{} = module) do
    iface_class = Util.get_highest_if_class(module.interface_classes)

    lines =
      for spec <- Map.get(@class_lines, iface_class, []),
          %Parameter{} = param <- [Builders.find_param(module, spec.name)],
          History.thinnable?(param),
          do: Map.merge(spec, %{param: param, series: spec.name}) |> Map.delete(:name)

    case {iface_class, lines} do
      # its calibration lines are numbers; anything else isn't plotted
      {:calibratable, [%{param: value} | _]} ->
        if Scalar.supported_type?(value.datainfo), do: lines, else: []

      {_class, [%{series: "value"} | _]} ->
        lines

      _no_value ->
        []
    end
  end

  @doc "The names of the parameters whose readings go into `secop_obj`'s plot."
  def param_list(secop_obj), do: secop_obj |> lines() |> Enum.map(& &1.param.name)

  @doc """
  The plot of `secop_obj`. A role's custom plot `spec` replaces a module's
  generic one; a lines plot without a trace to draw falls back to it.
  """
  def init(secop_obj, mode, spec)

  def init(%Module{} = module, mode, %LinesPlot{} = spec) do
    case Traces.resolve(module, spec) do
      :no_traces -> init(module, mode)
      entries -> TimePlot.build_lines(entries, spec, mode)
    end
  end

  def init(%Module{} = module, mode, %ArrayPlot{} = spec),
    do: module |> init(mode) |> put_index_labels(module, spec)

  def init(secop_obj, mode, _spec), do: init(secop_obj, mode)

  def init(secop_obj, mode \\ :live) do
    lines = lines(secop_obj)

    case long_array(lines) do
      {param, latest} -> ArrayLatest.plot(param, latest)
      nil -> build(lines, mode)
    end
  end

  @doc """
  The plot of the samples of an acquisition channel, `source` as in
  `SecantService.Acquisition.channel_source/2`. Lines break between cycles;
  there are no envelopes and no recording gaps.
  """
  def init_acquisition(%{sec_node_id: _, controller: _, role: _} = source, mode \\ :live) do
    window =
      case mode do
        :historical ->
          AcquisitionData.time_window(source, nil, nil)

        :live ->
          {from_ms, to_ms, _buttons, _active} = Builders.default_live_range_ms()
          AcquisitionData.time_window(source, from_ms, to_ms)
      end

    series =
      "value"
      |> Scalar.scalar_line_series(window.timestamps, window.values)
      |> Map.put(:sampling, false)
      |> Map.put(:connectNulls, false)

    option = Scalar.timeseries_option([series], source[:unit], mode)

    %{
      plottable: true,
      plot_type: :acquisition,
      acquisition_source: source,
      option: option,
      lines: %{"value" => %{series: "value", dtype: Scalar}}
    }
    |> Builders.put_resolution([Map.take(window, [:aggregated, :bucket_ms])])
  end

  @doc """
  Whether a role's custom plot `spec` can draw anything on `module`, from
  the description alone.
  """
  def drawable?(module, spec), do: Traces.drawable?(module, spec)

  @doc """
  Labels the index of an array plot from `spec`'s label source
  (`_indexLabels`), if that has no more entries than the plot has room for
  (see `SecantService.PlotDB.ArrayPlot`), and names its index axis. Other
  plots are returned as they are.
  """
  def put_index_labels(%{plot_type: :array_heatmap, option: option} = plot, module, spec) do
    labels = Traces.index_labels(module, spec, TimePlot.max_array_len())
    %{plot | option: label_index(option, :yAxis, labels, spec.axis_name)}
  end

  def put_index_labels(%{plot_type: :array_latest, option: option} = plot, module, spec) do
    labels = Traces.index_labels(module, spec, ArrayLatest.max_points())
    %{plot | option: label_index(option, :xAxis, labels, spec.axis_name)}
  end

  def put_index_labels(plot, _module, _spec), do: plot

  defp label_index(option, axis, labels, axis_name) do
    option = if labels == [], do: option, else: Map.put(option, :_indexLabels, labels)

    case {axis_name, option[axis]} do
      {name, %{} = index_axis} when is_binary(name) ->
        Map.put(option, axis, Map.put(index_axis, :name, name))

      _ ->
        option
    end
  end

  defp build(lines, mode) do
    case TimePlot.build(lines, mode) do
      :not_plottable -> not_plottable()
      plot -> plot
    end
  end

  # Checked before any history is loaded: a few minutes of a 350 000-element
  # spectrum would be far too much to fetch.
  defp long_array([%{param: param} | _]) do
    with true <- ArrayLatest.numeric_array?(param),
         {arr, _ts} = latest <- ArrayLatest.fetch_latest(param),
         true <- length(arr) > TimePlot.max_array_len() do
      {param, latest}
    else
      _ -> nil
    end
  end

  defp long_array([]), do: nil

  @doc """
  When readings of the parameter `name` are longer than a heatmap can carry
  (a spectrum may have 3 points until its first acquisition), the last array
  among them, `{array, ms}`, to rebuild the plot from. Otherwise nil.
  """
  def outgrown(%{plot_type: :array_heatmap, lines: lines}, name, datapoints) do
    # one long reading anywhere in the batch counts: it must not go into the
    # heatmap. The plot is rebuilt from the last array, long or not.
    long? = fn {arr, _ts} -> is_list(arr) and length(arr) > TimePlot.max_array_len() end

    if Map.has_key?(lines, name) and Enum.any?(datapoints, long?) do
      datapoints |> Enum.filter(&is_list(elem(&1, 0))) |> List.last()
    end
  end

  def outgrown(_plot, _name, _datapoints), do: nil

  def plottable?(%Parameter{} = parameter) do
    case parameter.datainfo do
      %{"type" => type} when is_number_type(type) or type == "enum" ->
        true

      %{"type" => "array"} = datainfo ->
        ArrayHeatmap.supported_type?(datainfo)

      %{"type" => "struct"} = datainfo ->
        StructDType.supported_type?(datainfo)

      _ ->
        false
    end
  end

  def plottable?(%Module{} = module) do
    case Builders.find_param(module, "value") do
      nil -> false
      param -> plottable?(param)
    end
  end

  @doc """
  The chart update for readings of the parameter `name`:
  `%{seriesUpdates: [%{seriesIndex:, data:}]}`, with `arrayLen` for a
  heatmap, or `%{snapshot:}` for a plot of the latest array. No updates for
  a parameter the plot doesn't draw.
  """
  def trace_updates(%{plot_type: :array_latest} = plot, datapoints, name),
    do: ArrayLatest.trace_updates(plot, datapoints, name)

  # a custom lines plot: one parameter can feed several traces
  def trace_updates(%{traces: traces, option: option}, datapoints, name) do
    updates =
      for entry <- Map.get(traces, name, []),
          index = series_index(option, entry.series),
          index != nil do
        # the points of a stack must stay in line (`TimePlot.build_lines/3`)
        keep_nil? = Map.get(entry, :stack) != nil

        data =
          for {value, ts} <- datapoints,
              point = [ts, Trace.extract(value, entry.path, entry.index)],
              keep_nil? or List.last(point) != nil,
              do: point

        %{seriesIndex: index, data: data}
      end

    %{seriesUpdates: updates}
  end

  def trace_updates(%{lines: lines, option: option}, datapoints, name) do
    case Map.get(lines, name) do
      nil ->
        %{seriesUpdates: []}

      %{series: series, dtype: ArrayHeatmap} ->
        %{
          seriesUpdates: ArrayHeatmap.series_updates(option, datapoints, series),
          arrayLen: ArrayHeatmap.array_len_from_datapoints(datapoints)
        }

      %{series: series, dtype: dtype} ->
        %{seriesUpdates: dtype.series_updates(option, datapoints, series)}
    end
  end

  def trace_updates(_plot, _datapoints, _name), do: %{seriesUpdates: []}

  defp series_index(%{series: series}, name),
    do: Enum.find_index(series, &(Map.get(&1, :name) == name))

  @doc "The parameters whose readings a loaded plot of `secop_obj` draws."
  def drawn_params(%{plot_type: :acquisition}, _secop_obj), do: []
  def drawn_params(%{traces: traces}, _secop_obj), do: Map.keys(traces)
  def drawn_params(_plot, secop_obj), do: param_list(secop_obj)

  def calibration_plot(%Module{} = module), do: Calibration.build(module)

  def not_plottable, do: %{plottable: false}
end
