defmodule SecantService.PlotDB.DTypes.Enum do
  @moduledoc "Plots enum values over time, each member in its own colour."

  @behaviour SecantService.PlotDB.DTypePlot

  alias SecantService.EnumColour
  alias SecantService.PlotDB.Builders

  @impl true
  def supported_type?(%{"type" => "enum"}), do: true
  def supported_type?(_), do: false

  @doc "The name and colour of an enum's members, by their number as a string."
  def enum_int_to_info(members) do
    Map.new(members, fn {k, v} -> {to_string(v), %{name: k, color: EnumColour.hex(v)}} end)
  end

  def enum_series(name, ts_list, val_list, members, y_val \\ 0) do
    info = enum_int_to_info(members)

    # the chart hook draws a band from each reading to the next
    %{
      name: name,
      type: "custom",
      _enumBand: true,
      encode: %{x: 0, y: 1},
      data: points(Enum.zip(val_list, ts_list), info, y_val)
    }
  end

  # Anything but an integer (a member missing from a struct) is no point; a number
  # that is no member is grey.
  defp points(datapoints, info, y_val) do
    for {v, ts} <- datapoints, is_integer(v) do
      %{name: name, color: color} =
        Map.get(info, to_string(v), %{name: to_string(v), color: "#888888"})

      %{value: [ts, y_val], name: "#{name} (#{v})", itemStyle: %{color: color}}
    end
  end

  @doc """
  The option of enum bands. `y_categories` gives value and target rows of their
  own.
  """
  def enum_timeseries_option(series, members, mode, y_categories \\ nil) do
    sorted_members = Enum.sort_by(members, fn {_name, val} -> val end)

    # without data: they only exist for the legend
    legend_series =
      Enum.map(sorted_members, fn {name, val} ->
        color = EnumColour.hex(val)

        %{
          name: "#{name} (#{val})",
          type: "line",
          data: [],
          symbol: "none",
          lineStyle: %{color: color, width: 4},
          itemStyle: %{color: color}
        }
      end)

    legend_names = Enum.map(sorted_members, fn {name, val} -> "#{name} (#{val})" end)

    y_axis =
      case y_categories do
        nil ->
          %{type: "value", min: -1, max: 1, show: false}

        cats ->
          %{type: "category", data: cats, axisTick: %{show: false}, axisLine: %{show: false}}
      end

    base = %{
      backgroundColor: "transparent",
      tooltip: %{trigger: "item", formatter: "{b}"},
      grid: %{top: 10, bottom: 40, left: 20, right: 160, containLabel: true},
      xAxis: %{type: "time"},
      yAxis: y_axis,
      # pages instead of wrapping into columns over the plot in narrow panels
      legend: %{
        type: "scroll",
        orient: "vertical",
        right: 0,
        top: 4,
        bottom: 4,
        data: legend_names
      },
      series: series ++ legend_series
    }

    base =
      case y_categories do
        nil ->
          base

        cats ->
          series_y = Map.new(cats, fn c -> {c, c} end)
          Map.put(base, :_enumSeriesY, series_y)
      end

    # to turn later readings into points
    info = enum_int_to_info(members)
    base = Map.put(base, :_enumMembers, Map.new(series, &{&1.name, info}))

    if mode == :historical do
      # the tools left of the legend, the plot below them
      base
      |> Map.update!(:grid, &%{&1 | top: 28})
      |> Builders.history_zoom(toolbox_right: 168, keep_outside: true)
    else
      {x_min, x_max, buttons, active} = Builders.default_live_range_ms()

      base
      |> Map.put(:xAxis, %{type: "time", min: x_min, max: x_max})
      |> Map.put(:_rangeButtons, buttons)
      |> Map.put(:_activeButton, active)
    end
  end

  @impl true
  def build_series(name, ts, vals, datainfo) do
    members = datainfo["members"] || %{}
    [enum_series(name, ts, vals, members)]
  end

  @impl true
  def series_updates(option, datapoints, series_name) do
    idx = Enum.find_index(option.series, fn s -> Map.get(s, :name) == series_name end) || 0
    info = get_in(option, [:_enumMembers, series_name]) || %{}

    y_val =
      case Map.get(option, :_enumSeriesY) do
        nil -> 0
        series_y -> Map.get(series_y, series_name, 0)
      end

    [%{seriesIndex: idx, data: points(datapoints, info, y_val)}]
  end
end
