defmodule SecantService.PlotDB.Window do
  @moduledoc """
  Server-side window, range, and overview fetches for interactive plots.

  Keeps window-fetching orchestration (`History.window`, setpoint holding,
  outgrown-array detection, envelope bands, and recording gaps) in `PlotDB`
  rather than inside the `HistoryDB` LiveComponent.
  """

  alias SecantService.AcquisitionData
  alias SecantService.PlotDB
  alias SecantService.PlotDB.Bands
  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.Gaps
  alias SecantService.PlotDB.History

  @earliest_window_ms -62_167_219_200_000

  @doc "Clamps a browser-supplied millisecond timestamp to the accepted window bounds."
  def clamp_range(from_ms, to_ms) do
    latest = System.os_time(:millisecond) + :timer.hours(24)
    from_ms = from_ms && from_ms |> max(@earliest_window_ms) |> min(latest) |> trunc()
    to_ms = to_ms |> max(from_ms || @earliest_window_ms) |> min(latest) |> trunc()
    {from_ms, to_ms}
  end

  @doc """
  Fetches older readings (`from_ms`..`to_ms`) to prepend to a live chart.
  Returns `{:rebuild, param}` when an array reading exceeds heatmap length.
  """
  def fetch_range(
        _secop_obj,
        %{plot_type: :acquisition, acquisition_source: source},
        from_ms,
        to_ms,
        req
      ) do
    window = AcquisitionData.time_window(source, from_ms, to_ms)

    %{
      aggregated: window.aggregated,
      bucket_ms: window.bucket_ms,
      seriesUpdates: [%{seriesIndex: 0, data: acquisition_points(window)}],
      from: from_ms,
      to: to_ms,
      req: req
    }
  end

  def fetch_range(secop_obj, plot, from_ms, to_ms, req) do
    lines = drawn_lines(secop_obj, plot)

    lines
    |> Enum.reduce_while({[], []}, fn %{param: param}, {acc, resolutions} ->
      window = History.window(param, from_ms, to_ms)
      datapoints = Enum.zip(window.values, window.timestamps)

      if PlotDB.outgrown(plot, param.name, datapoints) do
        {:halt, {:rebuild, param}}
      else
        res = Map.take(window, [:aggregated, :bucket_ms])
        {:cont, {[PlotDB.trace_updates(plot, datapoints, param.name) | acc], [res | resolutions]}}
      end
    end)
    |> case do
      {:rebuild, param} ->
        {:rebuild, param}

      {updates, resolutions} ->
        resolutions
        |> History.coarsest()
        |> Map.merge(updates |> Enum.reverse() |> merge_trace_updates())
        |> Map.merge(%{from: from_ms, to: to_ms, req: req})
        |> Map.merge(Gaps.reply(plot, lines, {from_ms, to_ms}))
    end
  end

  @doc """
  Fetches readings for a zoomed historical window (`from_ms`..`to_ms`),
  optionally including min/mean/max envelopes.
  """
  def fetch_window(
        _secop_obj,
        %{plot_type: :acquisition, acquisition_source: source},
        from_ms,
        to_ms,
        opts
      ) do
    window = AcquisitionData.time_window(source, trunc(from_ms), trunc(to_ms))

    %{
      aggregated: window.aggregated,
      bucket_ms: window.bucket_ms,
      seriesUpdates: [%{seriesIndex: 0, data: acquisition_points(window)}],
      envelopes: [],
      envelope_bucket_ms: nil,
      from: from_ms,
      to: to_ms,
      req: Keyword.get(opts, :req),
      gen: Keyword.get(opts, :gen),
      envelope: false
    }
  end

  def fetch_window(secop_obj, plot, from_ms, to_ms, opts) do
    envelope = Keyword.get(opts, :envelope, false)
    req = Keyword.get(opts, :req)
    gen = Keyword.get(opts, :gen)
    lines = drawn_lines(secop_obj, plot)

    windows =
      for line <- lines do
        opts = [envelope: envelope and Bands.eligible?(line)]
        window = History.window(line.param, trunc(from_ms), trunc(to_ms), opts)
        {values, timestamps} = held_window(plot, line, from_ms, window)
        {line, values, timestamps, Map.take(window, [:aggregated, :bucket_ms, :envelope])}
      end

    case outgrown_param(windows, plot) do
      nil ->
        windows
        |> window_reply(plot)
        |> Map.merge(%{from: from_ms, to: to_ms, req: req, gen: gen, envelope: envelope})
        |> Map.merge(Gaps.reply(plot, lines, {trunc(from_ms), trunc(to_ms)}))

      param ->
        {:rebuild, param}
    end
  end

  @doc "Reloads the full recording overview after toggling envelopes on or off."
  def fetch_overview(_secop_obj, %{plot_type: :acquisition, acquisition_source: source}, opts) do
    window = AcquisitionData.time_window(source, nil, nil)

    %{
      aggregated: window.aggregated,
      bucket_ms: window.bucket_ms,
      seriesUpdates: [%{seriesIndex: 0, data: acquisition_points(window)}],
      envelopes: [],
      envelope_bucket_ms: nil,
      gen: Keyword.get(opts, :gen),
      envelope: false
    }
  end

  def fetch_overview(secop_obj, plot, opts) do
    envelope = Keyword.get(opts, :envelope, false)
    gen = Keyword.get(opts, :gen)
    lines = drawn_lines(secop_obj, plot)

    windows =
      for line <- lines do
        {values, timestamps, resolution} =
          if line.setpoint? do
            Builders.fetch_held_param_window(line.param, :historical)
          else
            Builders.fetch_param_window(line.param, :historical,
              envelope: envelope and Bands.eligible?(line)
            )
          end

        {line, values, timestamps, resolution}
      end

    case outgrown_param(windows, plot) do
      nil ->
        windows
        |> window_reply(plot)
        |> Map.merge(%{gen: gen, envelope: envelope})
        |> Map.merge(Gaps.reply(plot, lines, {nil, nil}, fallback?: true))

      param ->
        {:rebuild, param}
    end
  end

  @doc """
  Strips large initial data arrays (`series[*].data`, `_envelopes`,
  `_arrayTimes`) from a loaded plot map once pushed to the browser, retaining
  only the lightweight metadata needed for live updates and window fetches.
  """
  def strip_payload(%{option: %{} = option} = plot) do
    stripped_option =
      option
      |> Map.drop([:_envelopes, :_arrayTimes])
      # the activity strip's entries went to the client; it is marked as there
      |> Map.replace_lazy(:_activity, &Map.put(&1, :entries, []))
      |> Map.update(:series, [], fn
        series when is_list(series) -> Enum.map(series, &Map.delete(&1, :data))
        other -> other
      end)

    plot
    |> Map.put(:option, stripped_option)
    |> Map.put(:_payload_stripped, true)
  end

  def strip_payload(plot), do: plot

  @doc "Merges a list of `PlotDB.trace_updates/3` maps into a single payload."
  def merge_trace_updates(updates) do
    series_updates = Enum.flat_map(updates, &Map.get(&1, :seriesUpdates, []))

    base =
      case updates |> Enum.map(&Map.get(&1, :arrayLen)) |> Enum.reject(&is_nil/1) do
        [] -> %{seriesUpdates: series_updates}
        lens -> %{seriesUpdates: series_updates, arrayLen: Enum.max(lens)}
      end

    case Enum.find_value(updates, &Map.get(&1, :arrayLatest)) do
      nil -> base
      latest -> Map.put(base, :arrayLatest, latest)
    end
  end

  @doc """
  Reloads the active live acquisition window for incremental live refreshes
  (`replace-chart-data`), preserving zoom/pan on the client.
  """
  def fetch_acquisition_replace(source, from_ms \\ nil, to_ms \\ nil) do
    window = AcquisitionData.time_window(source, from_ms, to_ms)

    %{
      aggregated: window.aggregated,
      bucket_ms: window.bucket_ms,
      seriesUpdates: [%{seriesIndex: 0, data: acquisition_points(window)}]
    }
  end

  defp acquisition_points(window),
    do: Enum.zip_with(window.timestamps, window.values, &[&1, &2])

  defp window_reply(windows, plot) do
    {updates, envelopes} =
      windows
      |> Enum.map(fn {line, values, timestamps, resolution} ->
        update = PlotDB.trace_updates(plot, Enum.zip(values, timestamps), line.param.name)
        {update, Bands.payload(plot.option, line.series, resolution[:envelope])}
      end)
      |> Enum.unzip()

    envelopes = Enum.reject(envelopes, &is_nil/1)

    windows
    |> Enum.map(&elem(&1, 3))
    |> History.coarsest()
    |> Map.merge(merge_trace_updates(updates))
    |> Map.merge(%{
      envelopes: envelopes,
      envelope_bucket_ms: envelopes |> Enum.map(& &1.bucket_ms) |> Enum.max(fn -> nil end)
    })
  end

  defp outgrown_param(windows, plot) do
    Enum.find_value(windows, fn {%{param: param}, values, timestamps, _} ->
      PlotDB.outgrown(plot, param.name, Enum.zip(values, timestamps)) && param
    end)
  end

  defp drawn_lines(_secop_obj, %{resolved: lines}), do: lines

  defp drawn_lines(secop_obj, plot) do
    lines = PlotDB.lines(secop_obj)

    case Map.get(plot, :lines) do
      %{} = drawn -> Enum.filter(lines, &Map.has_key?(drawn, &1.param.name))
      nil -> lines
    end
  end

  defp held_window(plot, %{param: param} = line, from_ms, window) do
    if line.setpoint? or from_ms <= start_ms(plot, param) do
      Builders.hold_from(param, from_ms, window.values, window.timestamps)
    else
      {window.values, window.timestamps}
    end
  end

  # where the plot starts, as its load found it (`Builders.put_starts/3`)
  defp start_ms(%{starts: starts}, %{name: name}) when is_map_key(starts, name),
    do: Map.fetch!(starts, name)

  defp start_ms(_plot, param), do: Builders.plot_start_ms(param)
end
