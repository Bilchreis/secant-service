defmodule SecantServiceWeb.Components.XYPlot do
  @moduledoc """
  One quantity against another, the `sv_xy_plot` widget of system views
  (`SecantServiceWeb.SystemView.Widgets.sv_xy_plot/1`). The browser draws it
  (the `XYChart` hook); the server loads the points, thinned in the
  database (`SecantService.PlotDB.XY`), and extends them with the page's
  live plot-data batches (`SecantServiceWeb.Components.XYPlot.Points`).

  ## What it shows

  With a `segment` quantity, the points from the latest change of its
  value on (the window below while it has no reading yet); otherwise the
  points of `window` seconds. Both end at the shown time: now in a live
  view, `at` in a historical one.

  ## Assigns

    * `quantities`: `%{x:, y:, series:, segment:}` as
      `SecantService.PlotDB.XY.Quantity` (series and segment may be nil);
    * `wants`: the `{module, parameter}` of each quantity, which the page
      forwards live reports of (it registers by sending the page
      `{:sv_xy_plot, id, wants}`);
    * `names`, `units`: the axis names and units (`%{x:, y:}`), and
      `series_name`, the series module's name for the legend;
    * `pair`: `:exact` or `{:asof, ms}`; `window`: seconds;
    * `scales`: `%{x:, y:}`, `"linear"` or `"log"`;
    * `at`: nil for a live plot; a time (Unix ms) for a historical one,
      which loads again when it changes, one load at a time;
    * `height`: in pixels.
  """
  use Phoenix.LiveComponent

  require Logger

  alias SecantService.PlotDB.XY
  alias SecantServiceWeb.Components.XYPlot.Points

  @max_points 20_000

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       config: nil,
       at: nil,
       loading: nil,
       client_ready: false,
       state: nil,
       data: nil,
       queued: [],
       registered: nil
     )}
  end

  @impl true
  # a batch of live reports, forwarded by the page
  def update(%{reports: reports}, socket) do
    cond do
      socket.assigns.at != nil or socket.assigns.config == nil ->
        {:ok, socket}

      socket.assigns.loading != nil ->
        {:ok, update(socket, :queued, &(&1 ++ [reports]))}

      true ->
        {:ok, apply_reports(socket, reports)}
    end
  end

  def update(assigns, socket) do
    config = config(assigns)
    at = assigns[:at]

    socket =
      socket
      |> assign(:id, assigns.id)
      |> assign(:height, assigns[:height] || 260)
      |> assign(:names, assigns.names)
      |> assign(:units, assigns.units)
      |> assign(:scales, assigns.scales)
      |> register(assigns, at)

    cond do
      socket.assigns.config != config ->
        socket
        |> assign(config: config, at: at, state: nil, data: nil, queued: [])
        |> load(at)
        |> then(&{:ok, &1})

      socket.assigns.at != at ->
        socket = assign(socket, :at, at)
        {:ok, if(socket.assigns.loading == nil, do: load(socket, at), else: socket)}

      true ->
        {:ok, socket}
    end
  end

  # what decides the points: a change of any of it loads again
  defp config(assigns) do
    q = assigns.quantities

    %{
      x: q.x,
      y: q.y,
      series: q[:series],
      segment: q[:segment],
      series_name: assigns[:series_name],
      y_name: assigns.names.y,
      pair: assigns[:pair] || :exact,
      window_us: (assigns[:window] || 3600) * 1_000_000,
      x_log: assigns.scales.x == "log",
      y_log: assigns.scales.y == "log"
    }
  end

  # a live plot asks the page for the reports of its quantities' parameters
  # (once connected: the first, static render runs in another process)
  defp register(socket, assigns, nil) do
    wants = assigns.wants

    if socket.assigns.registered == wants or not connected?(socket) do
      socket
    else
      send(self(), {:sv_xy_plot, assigns.id, wants})
      assign(socket, :registered, wants)
    end
  end

  defp register(socket, _assigns, _at), do: socket

  # -- loading ----------------------------------------------------------------

  defp load(socket, at) do
    config = socket.assigns.config

    socket
    |> assign(:loading, {at})
    |> start_async(:load, fn -> load_points(config, at) end)
  end

  @doc false
  # what a load of the plot ending at `at` (now, for nil) gives: rows
  # `{t_us, x, y, series_key}` and what the live extension starts from
  def load_points(config, at) do
    to = if at, do: at * 1000 + 999, else: System.os_time(:microsecond)

    {from, segment} =
      case config.segment && XY.segment_start(config.segment, to) do
        {start, value} -> {start - 1, {start, value}}
        nil -> {to - config.window_us, nil}
      end

    positive =
      Enum.filter([{0, config.y_log}, {1, config.x_log}], &elem(&1, 1)) |> Enum.map(&elem(&1, 0))

    rows =
      XY.aligned([config.y, config.x],
        from: from,
        to: to,
        pair: config.pair,
        max: @max_points,
        positive: positive
      )

    {rows, series_value} = with_series(config, rows, from, to)

    last_x =
      case config.pair do
        {:asof, _} -> XY.latest(config.x, to)
        :exact -> nil
      end

    # live reports at or before the newest loaded point were in the load;
    # not `to`, the server's clock, which a node's clock may lag
    until =
      case List.last(rows) do
        {t, _x, _y, _key} -> t
        nil -> from
      end

    %{
      rows: rows,
      until: until,
      segment: segment,
      series_value: series_value,
      last_x: last_x
    }
  end

  # each row's series: the value in force at its time
  defp with_series(%{series: nil}, rows, _from, _to),
    do: {Enum.map(rows, fn [t, y, x] -> {t, x, y, nil} end), nil}

  defp with_series(config, rows, from, to) do
    start =
      case XY.latest(config.series, from) do
        {_t, value} -> value
        nil -> nil
      end

    changes = XY.changes(config.series, from, to)

    {rows, _changes, _current} =
      Enum.reduce(rows, {[], changes, start}, fn [t, y, x], {acc, changes, current} ->
        {changes, current} = advance(changes, current, t)
        {[{t, x, y, current} | acc], changes, current}
      end)

    last = if changes == [], do: start, else: changes |> List.last() |> elem(1)
    {Enum.reverse(rows), last}
  end

  defp advance([{ct, v} | rest], _current, t) when ct <= t, do: advance(rest, v, t)
  defp advance(changes, current, _t), do: {changes, current}

  @impl true
  def handle_async(:load, {:ok, result}, socket), do: {:noreply, loaded(socket, result)}

  def handle_async(:load, {:exit, reason}, socket) do
    Logger.warning("x–y plot load failed: #{inspect(reason)}")
    {:noreply, loaded(socket, nil)}
  end

  # a load for a time chosen before the current one is dropped unshown,
  # and the current time loads
  defp loaded(%{assigns: %{loading: {at}, at: current}} = socket, _result) when at != current,
    do: socket |> assign(:loading, nil) |> load(current)

  # shows what was loaded and applies the live reports that came meanwhile
  defp loaded(socket, result) do
    {at} = socket.assigns.loading
    config = socket.assigns.config

    {state, series} =
      case result do
        nil -> {nil, []}
        result -> Points.loaded(config, result.rows, result)
      end

    socket =
      socket
      |> assign(loading: nil, state: state, data: %{series: series})
      |> push_data()

    queued = socket.assigns.queued
    socket = assign(socket, :queued, [])

    if state && at == nil,
      do: Enum.reduce(queued, socket, &apply_reports(&2, &1)),
      else: socket
  end

  defp apply_reports(%{assigns: %{state: nil}} = socket, _reports), do: socket

  defp apply_reports(socket, reports) do
    %{state: state, config: config, id: id} = socket.assigns
    {state, events} = Points.apply_batch(state, reports, config)
    socket = assign(socket, :state, state)

    socket =
      Enum.reduce(events, socket, fn
        :reset, socket ->
          push_event(socket, "xy-reset-#{id}", %{})

        {:add, series, muted}, socket ->
          push_event(socket, "xy-add-#{id}", %{series: series, mute: muted})
      end)

    # past the budget: load again, thinned
    if state.sent > @max_points, do: load(socket, nil), else: socket
  end

  # the hook announces itself; the points go out once both sides are ready
  @impl true
  def handle_event("xy-ready", _params, socket),
    do: {:noreply, socket |> assign(:client_ready, true) |> push_data()}

  defp push_data(%{assigns: %{client_ready: true, data: %{} = data}} = socket),
    do: push_event(socket, "xy-data-#{socket.assigns.id}", data)

  defp push_data(socket), do: socket

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="XYChart"
      phx-update="ignore"
      data-x-name={@names.x}
      data-x-unit={@units.x}
      data-x-scale={@scales.x}
      data-y-name={@names.y}
      data-y-unit={@units.y}
      data-y-scale={@scales.y}
      class="relative"
      style={"height: #{@height}px"}
      role="img"
      aria-label={"#{@names.y} against #{@names.x}"}
    >
      <div data-role="chart" class="absolute inset-0"></div>
      <div
        data-role="empty"
        class="absolute inset-0 grid place-items-center text-sm text-muted pointer-events-none"
      >
        No paired readings
      </div>
    </div>
    """
  end
end
