defmodule SecantService.PlotDB.DTypes.ArrayLatest do
  @moduledoc """
  Plots the latest reading of a long numeric array (a spectrum and the like) as
  value over array index, thinned so that narrow peaks survive.
  """

  import SecantService.Util, only: [from_ms: 1, is_unix_ms: 1]

  alias SecantService.PlotDB.DTypes.ArrayHeatmap
  alias SecantService.PlotDB.Thinning
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Parameter
  alias SecantService.SecNodes.Reading.Storage

  @max_points 4000

  @doc "The most points drawn of one reading."
  def max_points, do: @max_points
  # how many readings the time slider can step through
  @max_times 20_000

  def numeric_array?(%Parameter{datainfo: datainfo}), do: ArrayHeatmap.supported_type?(datainfo)
  def numeric_array?(_), do: false

  @doc "Latest stored reading of `param` as `{list, ms}`, or nil."
  def fetch_latest(param), do: latest(param, %{})

  @doc """
  The reading of `param` in force at `ms`, as `{list, ms}`, or nil. Readings are
  stored in microseconds; the browser only has milliseconds.
  """
  def fetch_at(param, ms) when is_unix_ms(ms),
    do: latest(param, %{end_timestamp: ms |> from_ms() |> DateTime.add(999, :microsecond)})

  def fetch_at(_param, _ms), do: nil

  defp latest(param, args) do
    param.id
    |> SecNodes.latest_reading(args)
    |> case do
      {:ok, nil} ->
        nil

      {:ok, record} ->
        case Storage.raw_value(record) do
          list when is_list(list) -> {list, DateTime.to_unix(record.timestamp, :millisecond)}
          _ -> nil
        end

      {:error, _} ->
        nil
    end
  end

  @doc "Times (ms, ascending) of the most recent readings, for the slider."
  def reading_times(param) do
    param.id
    |> SecNodes.readings(%{order: :desc}, query: [limit: @max_times, select: [:timestamp]])
    |> case do
      {:ok, records} ->
        records |> Enum.map(&DateTime.to_unix(&1.timestamp, :millisecond)) |> Enum.reverse()

      {:error, _} ->
        []
    end
  end

  @doc "What the browser gets to draw one reading."
  def snapshot({arr, ts}) do
    arr |> info(ts, nil) |> Map.delete(:unit) |> Map.put(:data, points(arr))
  end

  # the latest reading may be live and not stored yet
  defp with_latest(times, nil), do: times
  defp with_latest([], ts), do: [ts]

  defp with_latest(times, ts) do
    if List.last(times) < ts, do: times ++ [ts], else: times
  end

  @doc "The plot of `param`, starting from its latest reading `{list, ms}` or nil."
  def plot(param, latest) do
    {arr, ts} = latest || {[], nil}

    option =
      arr
      |> option(ts, param)
      |> Map.put(:_arrayTimes, with_latest(reading_times(param), ts))

    %{
      plottable: true,
      plot_type: :array_latest,
      option: option,
      _array_param: param.name
    }
  end

  def option(arr, ts, param) do
    unit = ArrayHeatmap.unit(param.datainfo)

    %{
      animation: false,
      backgroundColor: "transparent",
      grid: %{top: 28, bottom: 44, left: 76, right: 24},
      xAxis: %{
        type: "value",
        name: "index",
        nameLocation: "middle",
        nameGap: 26,
        min: 0,
        max: max(length(arr) - 1, 1),
        minInterval: 1
      },
      yAxis: %{
        type: "value",
        scale: true,
        name: if(unit, do: "#{param.name} (#{unit})", else: param.name),
        nameLocation: "middle",
        nameGap: 56,
        nameRotate: 90
      },
      tooltip: %{trigger: "axis"},
      series: [
        %{
          type: "line",
          name: param.name,
          showSymbol: false,
          lineStyle: %{width: 1.25},
          data: points(arr)
        }
      ],
      _arrayLatest: info(arr, ts, unit)
    }
  end

  @doc "The newest reading of a batch replaces the line."
  def trace_updates(%{_array_param: name}, datapoints, name) do
    case List.last(datapoints) do
      {arr, ts} when is_list(arr) ->
        %{snapshot: snapshot({arr, ts})}

      _ ->
        %{seriesUpdates: []}
    end
  end

  def trace_updates(_plot, _datapoints, _other_param), do: %{seriesUpdates: []}

  defp info(arr, ts, unit) do
    n = length(arr)
    %{t: ts, n: n, shown: min(n, @max_points), unit: unit}
  end

  @doc "`[[index, value], ...]`, thinned to at most `max_points/0`."
  def points(arr) do
    arr
    |> Enum.with_index()
    |> Enum.flat_map(fn {v, i} -> if is_number(v), do: [{i, v}], else: [] end)
    |> Thinning.minmax(div(@max_points, 2))
    |> Enum.map(fn {i, v} -> [i, v] end)
  end
end
