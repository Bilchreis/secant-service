defmodule SecantServiceWeb.Components.Sparkline do
  @moduledoc """
  Trend of a module's `value` (and `target`, when the module has a numeric
  one) over the last 10 minutes, shown on the dashboard cards and by the
  `sv_sparkline` widget of system views, which can also show any other
  numeric parameter in place of the value.

  The browser draws the lines (the `Sparkline` JS hook). The server only
  sends the history once, thinned out, and afterwards the few new readings
  of each 3 s plot-data batch, so it keeps no per-card buffer and re-sends
  no SVG.

  ## Assigns

    * `value_param`, `target_param`: the module's parameters (the target
      may be nil or not numeric, and is then left out). `value_param` may be
      any numeric parameter; one other than `value` is taken as recorded
      only when it changes, so its trend starts with the reading in force;
    * `height`: the height of the trend in pixels, 32 unless given;
    * `at`: nil for the live trend. A time (Unix ms) shows the 10 minutes
      before it instead, as recorded, and takes no live readings: the trend
      of a historical system view. Each new time loads its window; only one
      load runs at a time and the next is for the newest time, so a time
      that moves fast (playback) costs no more than the database can serve.
  """
  use Phoenix.LiveComponent

  require Logger

  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.History
  alias SecantServiceWeb.ValueFormat

  @window_ms 10 * 60 * 1000
  # history is reduced to the min and max of this many time buckets
  @buckets 120

  @impl true
  def update(%{append: reports, series: series}, socket) do
    points = to_points(reports)

    socket =
      if points == [] or series not in socket.assigns.series or socket.assigns.at != nil do
        socket
      else
        push_event(socket, "spark-add-#{socket.assigns.id}", %{s: series, p: points})
      end

    {:ok, socket}
  end

  def update(%{value_param: value_param} = assigns, socket) do
    target_param =
      case assigns[:target_param] do
        %{datainfo: datainfo} = param -> if ValueFormat.numeric?(datainfo), do: param
        _ -> nil
      end

    params =
      Enum.reject([{"value", value_param}, {"target", target_param}], &(elem(&1, 1) == nil))

    ids = Enum.map(params, fn {_, p} -> p.id end)
    at = assigns[:at]
    socket = assign(socket, :height, assigns[:height] || 32)

    cond do
      socket.assigns[:param_ids] != ids ->
        socket =
          socket
          |> assign(:id, assigns.id)
          |> assign(:param_ids, ids)
          |> assign(:params, params)
          |> assign(:series, Enum.map(params, &elem(&1, 0)))
          |> assign(:name, value_param.name)
          |> assign(:unit, ValueFormat.unit(value_param.datainfo))
          |> assign(:limits, limits(value_param.datainfo))
          |> assign(:at, at)
          |> assign(:history, nil)
          |> assign(:client_ready, false)
          |> load(at)

        {:ok, socket}

      socket.assigns.at != at ->
        socket = assign(socket, :at, at)
        {:ok, if(socket.assigns.loading == nil, do: load(socket, at), else: socket)}

      true ->
        {:ok, socket}
    end
  end

  # loads the window ending at `at` (now, for nil); `loading` holds the time
  # being loaded as `{at}`, so that nil is a time like any other
  defp load(socket, at) do
    params = socket.assigns.params

    socket
    |> assign(:loading, {at})
    |> start_async(:history, fn -> load_history(params, at) end)
  end

  @doc """
  The value's datainfo `min`/`max` as `{min, max}` (either may be nil), in the
  same units as the plotted readings. The hook uses them to keep noise from
  filling the whole card. Placeholder bounds like ±2^31 or ±1e308 say nothing
  about the expected range and are dropped.
  """
  def limits(datainfo) do
    {bound(datainfo["min"]), bound(datainfo["max"])}
  end

  defp bound(v) when is_number(v) and abs(v) < 1.0e9, do: v
  defp bound(_), do: nil

  # [[value, %{t: seconds}], ...] -> [[ms, value], ...]
  defp to_points(reports) do
    Enum.flat_map(reports, fn
      [value, %{t: t}] when is_number(t) ->
        case number(value) do
          nil -> []
          v -> [[trunc(t * 1000), v]]
        end

      _ ->
        []
    end)
  end

  defp number(v) when is_number(v), do: v
  defp number(_), do: nil

  defp load_history(params, at) do
    now = at || System.os_time(:millisecond)

    Map.new(params, fn {series, param} ->
      from = now - @window_ms

      {values, timestamps} =
        if History.thinnable?(param) do
          %{values: vs, timestamps: ts} =
            History.window(param, from, now, max_raw: @buckets * 2, max_buckets: @buckets)

          {vs, ts}
        else
          Builders.fetch_param_data_in_range(param, from, now)
        end

      # a setpoint or setting is only recorded when it changes: start with
      # the one in force
      {values, timestamps} =
        if series == "target" or param.name != "value",
          do: Builders.hold_from(param, from, values, timestamps),
          else: {values, timestamps}

      points =
        timestamps
        |> Enum.zip(values)
        |> Enum.flat_map(fn {t, v} ->
          case number(v) do
            nil -> []
            n -> [{t, n}]
          end
        end)
        |> Enum.sort_by(&elem(&1, 0))
        |> thin(@buckets)
        |> Enum.map(fn {t, v} -> [t, v] end)

      {series, points}
    end)
  end

  @doc """
  Reduces readings to the min and max of `buckets` equal-count chunks, in time
  order, so a short spike survives. Fewer readings pass through unchanged.
  """
  def thin(points, buckets) when length(points) <= 2 * buckets, do: points

  def thin(points, buckets) do
    points
    |> Enum.chunk_every(ceil(length(points) / buckets))
    |> Enum.flat_map(fn chunk ->
      lo = Enum.min_by(chunk, &elem(&1, 1))
      hi = Enum.max_by(chunk, &elem(&1, 1))
      [lo, hi] |> Enum.uniq() |> Enum.sort_by(&elem(&1, 0))
    end)
  end

  @impl true
  def handle_async(:history, {:ok, history}, socket), do: {:noreply, loaded(socket, history)}

  def handle_async(:history, {:exit, reason}, socket) do
    Logger.warning("Sparkline history failed: #{inspect(reason)}")
    {:noreply, loaded(socket, %{})}
  end

  # shows what was loaded, then loads the window of a time chosen meanwhile
  defp loaded(socket, history) do
    {at} = socket.assigns.loading

    socket =
      socket
      |> assign(:history, if(at, do: Map.put(history, :end, at), else: history))
      |> assign(:loading, nil)
      |> maybe_push_history()

    if socket.assigns.at == at, do: socket, else: load(socket, socket.assigns.at)
  end

  # the hook announces itself; history goes out once both sides are ready
  @impl true
  def handle_event("spark-ready", _params, socket) do
    socket = assign(socket, :client_ready, true)

    socket =
      if socket.assigns.history == nil and socket.assigns.loading == nil do
        load(socket, socket.assigns.at)
      else
        maybe_push_history(socket)
      end

    {:noreply, socket}
  end

  defp maybe_push_history(%{assigns: %{client_ready: true, history: history}} = socket)
       when is_map(history) do
    socket
    |> assign(:history, nil)
    |> push_event("spark-init-#{socket.assigns.id}", history)
  end

  defp maybe_push_history(socket), do: socket

  defp label(name, series, at) do
    what =
      cond do
        "target" in series -> "trend of value and target"
        name == "value" -> "trend"
        true -> "trend of #{name}"
      end

    span = if at, do: "the 10 minutes before the shown time", else: "the last 10 minutes"
    "#{what} over #{span}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="Sparkline"
      phx-update="ignore"
      data-label={@name}
      data-unit={@unit}
      data-min={elem(@limits, 0)}
      data-max={elem(@limits, 1)}
      class="relative"
      style={"height: #{@height}px"}
      role="img"
      aria-label={label(@name, @series, @at)}
    >
      <div
        data-role="empty"
        class="absolute inset-x-0 top-1/2 border-t border-dashed border-line"
      >
      </div>
      <div data-role="chart" class="absolute inset-0"></div>
    </div>
    """
  end
end
