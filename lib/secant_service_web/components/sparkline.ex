defmodule SecantServiceWeb.Components.Sparkline do
  @moduledoc """
  Trend of a module's `value` (and `target`, when the module has a numeric
  one) over the last 10 minutes, shown on the dashboard cards and by the
  `sv_sparkline` widget of system views, which can also show any other
  numeric parameter in place of the value.

  The browser draws the lines (the `Sparkline` JS hook). The server only
  sends the history once, thinned out (the page loads it for all its trends
  together, see `SecantServiceWeb.LiveTrends`), and afterwards the few new readings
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
      of a historical system view. The browser gets a longer stretch and
      follows the time in it by itself. The page loads that stretch, for all
      its trends together, when a trend asks for one that holds the time
      (`SecantServiceWeb.SystemView.History.Trends`).
  """
  use Phoenix.LiveComponent

  alias SecantService.PlotDB.Thinning
  alias SecantServiceWeb.LiveTrends
  alias SecantServiceWeb.ValueFormat

  @window_ms 10 * 60 * 1000
  # history is reduced to the min and max of this many time buckets
  @buckets 120

  @doc "The length of time that a trend shows, in ms."
  def window_ms, do: @window_ms

  @impl true
  # what the page loaded for a trend of a recorded time (nil: it failed; the
  # next time asks again)
  def update(%{stretch: stretch}, socket) do
    socket = assign(socket, asked: false, stretch: nil)

    cond do
      socket.assigns.at == nil -> {:ok, socket}
      stretch == nil -> {:ok, clear(socket)}
      holds?({stretch.from, stretch.to}, socket.assigns.at) -> {:ok, take(socket, stretch)}
      # the time has moved out of it meanwhile
      true -> {:ok, follow(socket)}
    end
  end

  # what the page loaded for a live trend (nil: it failed), unless the card has
  # other parameters or another time by now
  def update(%{loaded: {wanted, points}}, socket) do
    %{at: at, loading: loading, params: params} = socket.assigns

    if at == nil and loading and wanted(params) == wanted,
      do: {:ok, loaded(socket, if(points, do: lines(params, points), else: %{}))},
      else: {:ok, socket}
  end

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
    params = [{"value", value_param} | target_series(assigns[:target_param])]
    ids = Enum.map(params, fn {_, p} -> p.id end)
    at = assigns[:at]

    socket =
      assign(socket, height: assigns[:height] || 32, offline: assigns[:offline] || false)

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
          |> assign(loading: false, asked: false, stretch: nil)

        {:ok, if(at, do: follow(socket), else: load(socket))}

      socket.assigns.at != at ->
        {:ok, socket |> assign(:at, at) |> follow()}

      true ->
        {:ok, socket}
    end
  end

  defp target_series(%{datainfo: datainfo} = param),
    do: if(ValueFormat.numeric?(datainfo), do: [{"target", param}], else: [])

  defp target_series(_none), do: []

  # loads the last minutes of a live trend
  defp load(socket) do
    if connected?(socket),
      do: LiveTrends.request(socket.assigns.id, wanted(socket.assigns.params))

    assign(socket, :loading, true)
  end

  # asks the page for a stretch when the one the browser has does not hold the
  # window that ends at the chosen time
  defp follow(%{assigns: %{at: at, stretch: stretch, asked: asked}} = socket) do
    if holds?(stretch, at) or asked or not connected?(socket) do
      socket
    else
      send(self(), {:sv_trend, socket.assigns.id, wanted(socket.assigns.params)})
      # what waits for the browser is for an earlier time
      assign(socket, asked: true, history: nil)
    end
  end

  defp holds?({from, to}, at), do: from <= at - @window_ms and at <= to
  defp holds?(nil, _at), do: false

  defp wanted(params),
    do: for({series, param} <- params, do: %{id: param.id, held: held?(series, param)})

  # a setpoint or setting is only recorded when it changes: its line starts
  # with the one in force
  defp held?(series, param), do: series == "target" or param.name != "value"

  # the browser draws `end` until it hears of a newer time
  defp take(socket, %{from: from, to: to, points: points}) do
    %{params: params, at: at} = socket.assigns
    lines = Map.new(params, fn {series, param} -> {series, points[param.id] || []} end)
    held = for {series, param} <- params, held?(series, param), do: series

    socket
    |> assign(:stretch, {from, to})
    |> assign(:history, Map.merge(lines, %{from: from, to: to, end: at, held: held}))
    |> maybe_push_history()
  end

  # a failed load: no trend rather than the one of an earlier time. A browser
  # that is not ready yet asks again once it is.
  defp clear(%{assigns: %{client_ready: true, at: at, params: params}} = socket) do
    lines = Map.new(params, fn {series, _param} -> {series, []} end)

    socket
    |> assign(:history, Map.merge(lines, %{from: at - @window_ms, to: at, end: at, held: []}))
    |> maybe_push_history()
  end

  defp clear(socket), do: assign(socket, :history, nil)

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

  # the lines of a live trend, from the points the page loaded
  defp lines(params, points) do
    Map.new(params, fn {series, param} ->
      line =
        points
        |> Map.get(param.id, [])
        |> Enum.map(&List.to_tuple/1)
        |> thin(@buckets)
        |> Enum.map(&Tuple.to_list/1)

      {series, line}
    end)
  end

  @doc """
  Reduces readings to the min and max of `buckets` equal-count chunks, in time
  order, so a short spike survives. Fewer readings pass through unchanged.
  """
  def thin(points, buckets), do: Thinning.minmax(points, buckets)

  defp loaded(socket, history),
    do: socket |> assign(history: history, loading: false) |> maybe_push_history()

  # the hook announces itself; history goes out once both sides are ready
  @impl true
  def handle_event("spark-ready", _params, socket) do
    socket = assign(socket, :client_ready, true)

    case socket.assigns do
      %{history: %{}} -> {:noreply, maybe_push_history(socket)}
      # what was sent is no longer kept
      %{at: nil, loading: false} -> {:noreply, load(socket)}
      %{at: nil} -> {:noreply, socket}
      _ -> {:noreply, socket |> assign(:stretch, nil) |> follow()}
    end
  end

  defp maybe_push_history(%{assigns: %{client_ready: true, history: history}} = socket)
       when is_map(history) do
    # the time may have moved on in the stretch before the browser was ready
    %{stretch: stretch, at: at} = socket.assigns
    history = if holds?(stretch, at), do: %{history | end: at}, else: history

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
      data-offline={@offline}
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
