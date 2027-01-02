defmodule SecantService.PlotDB.Builders do
  @moduledoc """
  Helpers of the plot builders: a parameter's readings for a time window, the
  live range and the zoom.
  """

  import Ecto.Query
  import SecantService.Util, only: [is_node_time: 1, from_ms: 1, node_time_ms: 1, to_ms: 1]

  alias SecantService.NodeValues
  alias SecantService.PlotDB.History
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage

  @unthinned %{aggregated: false, bucket_ms: nil}

  def find_param(module, name) do
    Enum.find(module.parameters, &(&1.name == name))
  end

  @doc """
  The readings a plot of `param` starts with, as `{values, timestamps,
  resolution}`: of the live range, or, for `:historical`, of the whole session,
  thinned out by `SecantService.PlotDB.History`. The resolution says how far
  (`put_resolution/2`) and, for `:historical`, where the plot starts
  (`start_ms`, for `put_starts/3`).

  A historical plot holds the last reading from before its start there: with its own time,
  often days earlier, it would squeeze the recording against the right edge.
  """
  def fetch_param_window(param, mode, opts \\ [])

  def fetch_param_window(param, :historical, opts) do
    from_ms = plot_start_ms(param)

    window = History.window(param, from_ms, nil, Keyword.take(opts, [:envelope]))
    {values, timestamps} = hold_from(param, from_ms, window.values, window.timestamps)
    resolution = Map.take(window, [:aggregated, :bucket_ms, :envelope])
    {values, timestamps, Map.put(resolution, :start_ms, from_ms)}
  end

  def fetch_param_window(param, :live, _opts) do
    {values, timestamps} = fetch_live_data(param)
    {values, timestamps, @unthinned}
  end

  @doc """
  Puts on a historical plot how far its readings are thinned out (`_windowFetch`): the widest
  bucket of all. Other plots are returned as they are.
  """
  def put_resolution(%{option: %{_windowFetch: _}} = plot, resolutions) do
    resolution =
      case resolutions |> Enum.map(&envelope_bucket_ms/1) |> Enum.reject(&is_nil/1) do
        [] -> History.coarsest(resolutions)
        widths -> Map.put(History.coarsest(resolutions), :envelope_bucket_ms, Enum.max(widths))
      end

    put_in(plot, [:option, :_windowFetch], resolution)
  end

  def put_resolution(plot, _resolutions), do: plot

  @doc """
  Keeps where the lines of a historical plot start (`starts`, by parameter
  name), so that a zoom need not look it up again.
  """
  def put_starts(plot, lines, resolutions) do
    starts =
      for {line, %{start_ms: ms}} <- Enum.zip(lines, resolutions),
          into: %{},
          do: {line.param.name, ms}

    Map.put(plot, :starts, starts)
  end

  defp envelope_bucket_ms(%{envelope: %{bucket_ms: bucket_ms}}), do: bucket_ms
  defp envelope_bucket_ms(_resolution), do: nil

  defp fetch_live_data(param) do
    {from_ms, to_ms, _buttons, _active} = default_live_range_ms()
    windowed = fetch_param_data_in_range(param, from_ms, to_ms)

    case windowed do
      {[], []} ->
        if any_data?(param), do: windowed, else: current_value(param)

      _ ->
        windowed
    end
  end

  @doc """
  Like `fetch_param_window/2`, for a setpoint. It is only recorded when it
  changes, so a live window also gets the last reading from before it, pinned
  to its start.
  """
  def fetch_held_param_window(param, :live) do
    {from_ms, _to_ms, _buttons, _active} = default_live_range_ms()
    {values, timestamps} = fetch_live_data(param)
    {values, timestamps} = hold_from(param, from_ms, values, timestamps)
    {values, timestamps, @unthinned}
  end

  def fetch_held_param_window(param, mode), do: fetch_param_window(param, mode)

  @doc """
  Puts the last reading before `from_ms`, if there is one, in front of
  `values`/`timestamps`, at `from_ms`.

  Also when `from_ms` lies inside a recording gap: the chart hook draws nothing
  of a setpoint there, but needs the value where the line resumes.
  """
  def hold_from(_param, nil, values, timestamps), do: {values, timestamps}

  def hold_from(param, from_ms, values, timestamps) do
    case last_before(param, from_ms) do
      nil -> {values, timestamps}
      value -> {[value | values], [trunc(from_ms) | timestamps]}
    end
  end

  defp last_before(param, from_ms) do
    end_ts = from_ms(trunc(from_ms) - 1)

    [param.id]
    |> SecNodes.latest_readings(at: end_ts)
    |> Map.values()
    |> Storage.value_timestamp_lists()
    |> case do
      {[value | _], _} -> value
      _ -> nil
    end
  end

  @doc """
  Whether anything was ever recorded of a parameter, to tell it from a live
  range without readings.
  """
  def any_data?(param) do
    case SecNodes.latest_reading(param.id) do
      {:ok, nil} -> false
      {:ok, _record} -> true
      # a passing database error: rather assume there is data
      {:error, _} -> true
    end
  end

  def fetch_param_data_in_range(param, from_ms, to_ms) do
    args =
      %{}
      |> maybe_put(:start_timestamp, from_ms && from_ms(from_ms))
      |> maybe_put(:end_timestamp, to_ms && from_ms(to_ms))

    select = Enum.uniq([:timestamp, Storage.column(param), :value_json])

    param.id
    |> SecNodes.readings!(args, query: [select: select])
    |> Storage.value_timestamp_lists()
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  @doc """
  Where the historical plot of `param` begins (Unix milliseconds): at the start
  of its session.

  Only a parameter's first reading can carry an older time (that of its last
  change, sent on activation). If the second does too, the node's clock runs
  behind the server's, and the plot begins at that reading, so that it hides no
  recorded data.
  """
  def plot_start_ms(param) do
    started = SecNodes.parameter_session_started_at(param)
    started_ms = to_ms(started)

    case second_reading_ms(param, started) do
      ms when is_integer(ms) and ms < started_ms -> ms
      _ -> started_ms
    end
  end

  # distinct timestamps: a reading may be stored twice
  defp second_reading_ms(param, started) do
    query =
      from r in "readings",
        where: r.parameter_id == ^param.id and r.timestamp < ^DateTime.to_naive(started),
        distinct: true,
        order_by: r.timestamp,
        limit: 2,
        select: r.timestamp

    case Repo.all(query) do
      [_first, ts] -> to_ms(ts)
      _ -> nil
    end
  end

  # the value the node services hold; never reads from the device
  defp current_value(param) do
    parameter = SecNodes.get_parameter!(param.id)

    case NodeValues.get_value(
           parameter.module.sec_node.node_id,
           parameter.module.name,
           parameter.name
         ) do
      {:ok, %{data_report: [value, %{t: ts}]}} when is_node_time(ts) ->
        {[SecantService.ValuePath.stringify(value)], [node_time_ms(ts)]}

      _ ->
        {[], []}
    end
  end

  @doc """
  Zoom for a historical plot: mouse-wheel and drag zoom on its time axes, a
  box-zoom tool and a reset. `_windowFetch` makes the chart ask for the readings
  of the window it is zoomed to.

  Options: `x_axes:` the number of time axes zoomed together, `toolbox_right:`
  the tools' distance from the right edge in pixels, and `keep_outside: true`
  for plots whose readings hold until the next one (heatmaps, enum bands):
  ECharts then keeps the reading before the window, which reaches into it.
  """
  def history_zoom(option, opts \\ []) do
    axes =
      case Keyword.get(opts, :x_axes, 1) do
        1 -> 0
        n -> Enum.to_list(0..(n - 1))
      end

    filter = if Keyword.get(opts, :keep_outside, false), do: "none", else: "filter"

    option
    |> Map.put(:_windowFetch, %{aggregated: false, bucket_ms: nil})
    |> Map.put(:dataZoom, [%{type: "inside", xAxisIndex: axes, filterMode: filter}])
    |> Map.put(:toolbox, %{
      right: Keyword.get(opts, :toolbox_right, 8),
      top: 0,
      feature: %{
        dataZoom: %{xAxisIndex: axes, yAxisIndex: "none", filterMode: filter},
        restore: %{}
      }
    })
  end

  @doc """
  The range of the configured default range button, `{from_ms, to_ms, buttons,
  active index}`. Both ends are nil for the "all" button: everything is fetched,
  as for a historical plot.
  """
  def default_live_range_ms do
    config = Application.fetch_env!(:secant_service, :plot_db)
    buttons = Keyword.fetch!(config, :range_buttons)
    active = Keyword.fetch!(config, :default_active_range_index)
    now_ms = DateTime.utc_now() |> DateTime.to_unix(:millisecond)
    {x_min, x_max} = compute_range(Enum.at(buttons, active), now_ms)
    {x_min, x_max, buttons, active}
  end

  def compute_range(%{step: "all"}, _now_ms), do: {nil, nil}

  def compute_range(%{step: step, count: count}, now_ms) do
    ms =
      case step do
        "minute" -> count * 60 * 1_000
        "hour" -> count * 3_600 * 1_000
        "day" -> count * 86_400 * 1_000
        _ -> 0
      end

    {now_ms - ms, now_ms}
  end
end
