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
  view, `at` in a historical one. A live window loads again each time it
  has moved on by a tenth, so the oldest points go in steps.

  ## Live

  A load reads the database, plus what the node's writer has received but
  not yet stored (`SecantService.NodeDBWriter.pending/2`, asked first), so
  the seconds before the next write are not missing. Live reports that
  arrive while a load runs, or before the hook is ready, wait and follow the
  loaded points; those the load already covered are skipped.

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
    * `node`: the uuid of the node's session, whose writer a live load asks
      for readings not yet stored;
    * `height`: in pixels.
  """
  use Phoenix.LiveComponent

  require Logger

  alias SecantService.NodeDBWriter
  alias SecantService.PlotDB.XY
  alias SecantService.SecNodes.Reading
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.Components.XYPlot.Points

  @max_points 20_000
  # a live load keeps half, so live points have room before the next one
  @live_points div(@max_points, 2)
  # a live load that failed loads again with a batch at least this much later
  @retry_ms 10_000
  # seconds
  @min_window 60
  # how far ahead of the server's clock a node's may run (µs)
  @node_clock_ahead 86_400_000_000
  # live batches kept while a load runs or the hook is not ready (5 min)
  @max_queued 100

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
       failed_at: nil,
       registered: nil
     )}
  end

  @impl true
  # a batch of live reports, forwarded by the page
  def update(%{reports: reports}, socket) do
    cond do
      socket.assigns.at != nil or socket.assigns.config == nil ->
        {:ok, socket}

      socket.assigns.loading != nil or not socket.assigns.client_ready ->
        {:ok, update(socket, :queued, &Enum.take(&1 ++ [reports], -@max_queued))}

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
        |> assign(config: config, at: at, state: nil, data: nil, queued: [], failed_at: nil)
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
      node: assigns[:node],
      pair: pair(assigns[:pair]),
      # a shorter window would load again with nearly every batch
      window_us: max(assigns[:window] || 3600, @min_window) * 1_000_000,
      x_log: assigns.scales.x == "log",
      y_log: assigns.scales.y == "log"
    }
  end

  defp pair({:asof, ms}) when is_number(ms) and ms >= 0, do: {:asof, round(ms)}
  defp pair(_pair), do: :exact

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

  # `keep`: the points replace live points of the same plot, and the chart
  # keeps its view (zoom, legend selection)
  defp load(socket, at, keep \\ false) do
    config = socket.assigns.config

    socket
    |> assign(:loading, {at, keep})
    |> start_async(:load, fn -> load_points(config, at) end)
  end

  @doc false
  # what a load of the plot ending at `at` (now, for nil) gives: rows
  # `{t_us, x, y, series_key}` and what the live extension starts from
  def load_points(config, at) do
    # before the database: a reading stored meanwhile is then in both, and
    # skipped as one the load covered
    pending = if at == nil, do: pending_reports(config), else: %{}
    # a live load ends now, by the server's clock; its statements read
    # what a node stamped ahead of it as well, as the live batches show it
    {now, to} =
      case at do
        nil ->
          now = System.os_time(:microsecond)
          {now, now + @node_clock_ahead}

        at ->
          {at * 1000 + 999, at * 1000 + 999}
      end

    # one snapshot: the writer storing between two statements would leave
    # them disagreeing (a series change, an x the points lack)
    XY.snapshot(fn ->
      {from, segment} = span(config, to, now)

      rows =
        XY.aligned([config.y, config.x],
          from: from,
          to: to,
          pair: config.pair,
          max: max_points(at),
          positive: positive(config)
        )

      {rows, series} = with_series(config, rows, from, to)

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
        from: from,
        segment: segment,
        series_value: series_value(series),
        series_history: series,
        recent_x: recent_x(config, at, until, to),
        unmatched: unmatched(config, at, until, to),
        pending: pending
      }
    end)
  end

  # from the latest change of the segment value on, or the window
  defp span(config, to, now) do
    case config.segment && XY.segment_start(config.segment, to) do
      {start, value} -> {start - 1, {start, value}}
      nil -> {now - config.window_us, nil}
    end
  end

  defp max_points(nil), do: @live_points
  defp max_points(_at), do: @max_points

  # the indices of the quantities on a log axis (y first, as loaded)
  defp positive(config),
    do: for({i, true} <- [{0, config.y_log}, {1, config.x_log}], do: i)

  # as-of pairing of live y readings after the newest loaded point: the x
  # readings stored from the tolerance before it on (a y not yet stored
  # may be older than the newest stored x)
  defp recent_x(%{pair: {:asof, ms}} = config, nil, until, to),
    do: XY.recent(config.x, until - ms * 1000, to, Points.max_recent_x())

  defp recent_x(_config, _at, _until, _to), do: []

  # exact pairing of live readings: the stored readings after the newest
  # loaded point have no stored partner (the newest pair is always kept);
  # theirs may still be in the writer
  defp unmatched(%{pair: :exact} = config, nil, until, to) do
    %{
      x: XY.recent(config.x, until + 1, to, Points.max_recent_x()),
      y: XY.recent(config.y, until + 1, to, Points.max_recent_x())
    }
  end

  defp unmatched(_config, _at, _until, _to), do: %{x: [], y: []}

  # what the node's writer has received but not stored, as live reports
  defp pending_reports(%{node: nil}), do: %{}

  defp pending_reports(config) do
    roles = for role <- [:x, :y, :series, :segment], q = config[role], q != nil, do: {role, q}
    ids = roles |> Enum.map(fn {_, q} -> q.parameter_id end) |> Enum.uniq()
    rows = NodeDBWriter.pending(config.node, ids)

    Map.new(roles, fn {role, q} ->
      {role,
       for row <- rows, row.parameter_id == q.parameter_id do
         [
           Storage.raw_value(struct(Reading, row)),
           %{t_us: DateTime.to_unix(row.timestamp, :microsecond)}
         ]
       end}
    end)
  end

  # each row's series: the value in force at its time
  # and the latest values of the series with their times, the one in force
  # at the end last (`[{t_us, value}]`)
  defp with_series(%{series: nil}, rows, _from, _to),
    do: {Enum.map(rows, fn [t, y, x] -> {t, x, y, nil} end), []}

  defp with_series(config, rows, from, to) do
    start = XY.latest(config.series, from)
    changes = XY.changes(config.series, from, to)

    {rows, _changes, _current} =
      Enum.reduce(rows, {[], changes, start && elem(start, 1)}, fn [t, y, x],
                                                                   {acc, changes, current} ->
        {changes, current} = advance(changes, current, t)
        {[{t, x, y, current} | acc], changes, current}
      end)

    history = if start, do: [start | changes], else: changes
    {Enum.reverse(rows), Enum.take(history, -Points.max_series_changes())}
  end

  defp series_value([]), do: nil
  defp series_value(history), do: history |> List.last() |> elem(1)

  defp advance([{ct, v} | rest], _current, t) when ct <= t, do: advance(rest, v, t)
  defp advance(changes, current, _t), do: {changes, current}

  @impl true
  def handle_async(:load, {:ok, result}, socket), do: {:noreply, loaded(socket, result)}

  def handle_async(:load, {:exit, reason}, socket) do
    Logger.warning("x–y plot load failed: #{inspect(reason)}")
    socket = assign(socket, :failed_at, System.monotonic_time(:millisecond))

    case socket.assigns do
      # a reload of points still shown: they stay, and grow until it is
      # tried again
      %{loading: {nil, true}, at: nil, state: %Points{}} ->
        {:noreply, socket |> assign(:loading, nil) |> flush()}

      _ ->
        {:noreply, loaded(socket, nil)}
    end
  end

  # a load for a time chosen before the current one is dropped unshown,
  # and the current time loads
  defp loaded(%{assigns: %{loading: {at, _keep}, at: current}} = socket, _result)
       when at != current,
       do: socket |> assign(:loading, nil) |> load(current)

  # shows what was loaded, then the readings not yet stored and the live
  # reports that came meanwhile
  defp loaded(socket, result) do
    {at, keep} = socket.assigns.loading
    config = socket.assigns.config

    {state, data} =
      case result do
        nil ->
          {nil, %{series: [], failed: true}}

        result ->
          previous = if keep, do: socket.assigns.state
          {state, series} = Points.loaded(config, result.rows, result, previous)
          {state, %{series: series, keep: keep}}
      end

    queued =
      if state && at == nil,
        do: [result.pending | socket.assigns.queued],
        else: []

    failed_at = if state, do: nil, else: socket.assigns.failed_at

    socket
    |> assign(loading: nil, state: state, data: data, queued: queued, failed_at: failed_at)
    |> flush()
  end

  # once the hook is ready and no load runs: the loaded points, then the
  # waiting reports, until one of them starts a load again
  defp flush(%{assigns: %{client_ready: true, loading: nil}} = socket) do
    queued = socket.assigns.queued

    socket
    |> push_data()
    |> assign(:queued, [])
    |> drain(queued)
  end

  defp flush(socket), do: socket

  defp drain(socket, []), do: socket

  defp drain(%{assigns: %{loading: nil}} = socket, [reports | rest]),
    do: socket |> apply_reports(reports) |> drain(rest)

  defp drain(socket, rest), do: update(socket, :queued, &(rest ++ &1))

  defp apply_reports(%{assigns: %{state: nil}} = socket, _reports), do: retry(socket)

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

    # past the budget, or the window moved on by a tenth: load again (not
    # before @retry_ms after a reload failed)
    if (state.sent > @max_points or window_moved?(state, config)) and may_load?(socket),
      do: load(socket, nil, true),
      else: socket
  end

  # a live load that failed loads again with a later batch, at most every
  # @retry_ms: while the node reports, the plot comes back by itself
  defp retry(%{assigns: %{failed_at: failed_at}} = socket) when is_integer(failed_at) do
    if may_load?(socket), do: load(socket, nil), else: socket
  end

  defp retry(socket), do: socket

  defp may_load?(%{assigns: %{failed_at: nil}}), do: true

  defp may_load?(%{assigns: %{failed_at: failed_at}}),
    do: System.monotonic_time(:millisecond) - failed_at >= @retry_ms

  @doc false
  # a live window without a segment has moved on by more than a tenth
  def window_moved?(%{segment: nil, from: from}, %{window_us: window}),
    do: System.os_time(:microsecond) - window > from + div(window, 10)

  def window_moved?(_state, _config), do: false

  # the hook announces itself (again after its chart was rebuilt: the
  # points it was sent are no longer kept, so they load again)
  @impl true
  def handle_event("xy-ready", _params, socket) do
    socket = assign(socket, :client_ready, true)

    case socket.assigns do
      %{loading: nil, data: nil, config: %{}, at: at} -> {:noreply, load(socket, at)}
      _ -> {:noreply, flush(socket)}
    end
  end

  # the points go out once; they are not kept after
  defp push_data(%{assigns: %{data: %{} = data}} = socket),
    do: socket |> push_event("xy-data-#{socket.assigns.id}", data) |> assign(:data, nil)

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
