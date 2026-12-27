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

  ## Historical

  A load for a time gives more than the plot shows then: the whole run of the
  `segment` that the time lies in, or a stretch around the window. Each point
  carries its time, and the browser moves along them by itself. Only a time
  outside of that loads again, one load at a time and every one shown, so that
  the plot keeps up with a time that moves fast. Loads that follow each other
  closely give few points; all of them come once the time stays.

  A run with more than 20 000 points is thinned as a whole, so the last points
  before the time may be missing. Once the time stays, the points up to it are
  loaded for it alone, thinned from there, which keeps the last one.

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
    * `at`: nil for a live plot; a time (Unix ms) for a historical one;
    * `nodes`: `%{x:, y:, series:, segment:}`, for each quantity the uuid of
      its node's session, whose writer a live load asks for readings not yet
      stored; nil for a historical plot;
    * `offline`: `{:live | :historical, tooltip}` for the mark on the plot of a
      node that is disconnected or was not recorded, else nil; a change of it loads nothing;
    * `height`: in pixels.
  """
  use Phoenix.LiveComponent

  import SecantServiceWeb.SystemViewComponents.OfflineMark

  require Logger

  alias Phoenix.LiveView.JS
  alias SecantService.AcquisitionData
  alias SecantService.NodeDBWriter
  alias SecantService.PlotDB.XY
  alias SecantService.SecNodes.Reading
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.Components.XYPlot.Points

  @max_points 20_000
  # a live load keeps half, so live points have room before the next one
  @live_points div(@max_points, 2)
  # a historical load soon after another one (ms): the time is moving across
  # runs, and each is shown only for a moment
  @passing_ms 250
  @passing_points 1_500
  # how long after such a load the rest of its points are loaded, if the time
  # is still within them; also how long the time must stay in a thinned run
  # until the points up to it are loaded
  @settled_ms 400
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
       # of a historical plot: the times `{from, to}` that the browser has the
       # points for, and the run they are of
       holds: nil,
       run: nil,
       # what loads for one time in it need, if its points may be thinned
       # (`put_recorded/3`); such a load while it runs (`{ref, at}`), and the
       # time of the last one
       thinned: nil,
       exact: nil,
       exact_at: nil,
       # when its last load ended (ms), and the load whose points are few
       loaded_at: nil,
       passing: nil,
       registered: nil,
       acquisition_eligible?: false,
       data_source: :value,
       user_chose_source: nil,
       acq_reload_pending?: false
     )}
  end

  @impl true
  # a batch of live reports, forwarded by the page
  def update(%{reports: reports}, socket) do
    cond do
      socket.assigns.at != nil or socket.assigns.config == nil ->
        {:ok, socket}

      socket.assigns.data_source == :acquisition ->
        {:ok, socket}

      socket.assigns.loading != nil or not socket.assigns.client_ready ->
        {:ok, update(socket, :queued, &Enum.take(&1 ++ [reports], -@max_queued))}

      true ->
        {:ok, apply_reports(socket, reports)}
    end
  end

  # all points of what was loaded in passing, if it is still what is shown
  def update(%{settled: passing}, socket) do
    %{at: at, loading: loading, passing: current} = socket.assigns

    if current == passing and loading == nil and holds?(socket),
      do: {:ok, load_recorded(socket, at, max_points())},
      else: {:ok, socket}
  end

  # the time has stayed in a thinned run: the points up to it
  def update(%{rested: at}, socket) do
    if socket.assigns.at == at and socket.assigns.exact == nil and may_rest?(socket),
      do: {:ok, load_exact(socket, at)},
      else: {:ok, socket}
  end

  # an incremental acquisition cycle opened, stored chunks, or finalised
  def update(%{acquisition_update: _cycle_id}, socket) do
    socket =
      cond do
        socket.assigns.at != nil or socket.assigns.config == nil or
          not socket.assigns.acquisition_eligible? or
            socket.assigns.config.acquisition.mode != :incremental ->
          socket

        socket.assigns.data_source == :value ->
          if socket.assigns.user_chose_source == nil and socket.assigns.loading == nil and
               AcquisitionData.has_data?(socket.assigns.config.acquisition) do
            socket
            |> assign(
              data_source: :acquisition,
              queued: [],
              state: nil,
              acq_reload_pending?: false
            )
            |> load(nil, false)
          else
            socket
          end

        socket.assigns.loading != nil ->
          assign(socket, :acq_reload_pending?, true)

        true ->
          load(socket, nil, true)
      end

    {:ok, socket}
  end

  def update(assigns, socket) do
    config = config(assigns)
    at = assigns[:at]
    eligible? = acquisition_eligible?(config.acquisition, at)

    socket =
      socket
      |> assign(:id, assigns.id)
      |> assign(:height, assigns[:height] || 260)
      # the tooltip of the mark while a node is disconnected, else nil or false
      |> assign(:offline, assigns[:offline])
      |> assign(:names, assigns.names)
      |> assign(:units, assigns.units)
      |> assign(:scales, assigns.scales)
      |> assign(:acquisition_eligible?, eligible?)
      |> register(assigns, at)

    cond do
      socket.assigns.config != config ->
        initial_source = if eligible?, do: :acquisition, else: :value

        socket
        |> assign(
          config: config,
          at: at,
          state: nil,
          data: nil,
          queued: [],
          failed_at: nil,
          holds: nil,
          run: nil,
          thinned: nil,
          data_source: initial_source,
          user_chose_source: nil,
          acq_reload_pending?: false
        )
        |> load(at)
        |> then(&{:ok, &1})

      socket.assigns.at != at ->
        socket = assign(socket, :at, at)

        {:ok,
         if(socket.assigns.loading == nil and not holds?(socket),
           do: follow(socket, at),
           else: rest(socket)
         )}

      true ->
        {:ok, socket}
    end
  end

  # a time that the points do not hold
  defp follow(socket, nil), do: load(socket, nil)

  defp follow(%{assigns: %{loaded_at: loaded_at}} = socket, at) do
    passing? =
      loaded_at != nil and System.monotonic_time(:millisecond) - loaded_at < passing_ms()

    load_recorded(socket, at, if(passing?, do: @passing_points, else: max_points()))
  end

  # loads the points up to the time, if it stays
  defp rest(socket) do
    if may_rest?(socket) do
      %{id: id, at: at} = socket.assigns
      send_update_after(__MODULE__, [id: id, rested: at], @settled_ms)
    end

    socket
  end

  # Not before the points of the run are all there and the browser has them,
  # and once for a time.
  defp may_rest?(%{assigns: %{thinned: %{}, loading: nil, passing: nil} = assigns} = socket),
    do: assigns.client_ready and assigns.exact_at != assigns.at and holds?(socket)

  defp may_rest?(_socket), do: false

  # tests set fewer
  defp max_points, do: Application.get_env(:secant_service, :xy_plot_max_points, @max_points)

  # tests set how close loads must be
  defp passing_ms, do: Application.get_env(:secant_service, :xy_plot_passing_ms, @passing_ms)

  defp holds?(%{assigns: %{at: at, holds: {from, to}}}) when is_integer(at),
    do: from <= at and at <= to

  defp holds?(_socket), do: false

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
      nodes: assigns[:nodes],
      acquisition: assigns[:acquisition],
      pair: pair(assigns[:pair]),
      # a shorter window would load again with nearly every batch
      window_us: max(assigns[:window] || 3600, @min_window) * 1_000_000,
      x_log: assigns.scales.x == "log",
      y_log: assigns.scales.y == "log"
    }
  end

  defp pair({:asof, ms}) when is_number(ms) and ms >= 0, do: {:asof, round(ms)}
  defp pair(_pair), do: :exact

  defp acquisition_eligible?(%{mode: :incremental}, _at), do: true
  defp acquisition_eligible?(%{mode: :end_of_cycle}, at) when at != nil, do: true
  defp acquisition_eligible?(_acquisition, _at), do: false

  # a live plot asks the page for the reports of its quantities' parameters
  # (once connected: the first, static render runs in another process)
  defp register(socket, assigns, nil) do
    wants = assigns.wants

    # the session whose acquisition cycles it shows
    acq_session =
      case assigns[:acquisition] do
        %{mode: :incremental, sec_node_id: uuid} -> uuid
        _ -> nil
      end

    reg = {wants, acq_session}

    if socket.assigns.registered == reg or not connected?(socket) do
      socket
    else
      send(self(), {:sv_xy_plot, assigns.id, wants, acq_session})
      assign(socket, :registered, reg)
    end
  end

  defp register(socket, _assigns, _at), do: socket

  # -- loading ----------------------------------------------------------------

  # `keep`: the points replace live points of the same plot, and the chart
  # keeps its view (zoom, legend selection)
  defp load(socket, at, keep \\ false) do
    config = socket.assigns.config
    choice = source_choice(socket)

    socket
    |> assign(:loading, {at, keep, choice})
    |> assign(:acq_reload_pending?, false)
    |> assign(:passing, nil)
    |> start_async(:load, fn -> load_points(config, at, choice, max_points()) end)
  end

  defp load_recorded(socket, at, max) do
    config = socket.assigns.config
    choice = source_choice(socket)

    socket
    |> assign(:loading, {at, false, choice})
    |> assign(:passing, if(max < max_points(), do: make_ref()))
    |> start_async(:load, fn -> load_points(config, at, choice, max) end)
  end

  # Beside the loads of runs, which it does not hold up; one at a time.
  defp load_exact(socket, at) do
    %{config: config, thinned: %{ref: ref, info: info}} = socket.assigns
    to = at * 1000 + 999
    from = if info.segment, do: info.from, else: to - config.window_us
    max = max_points()

    socket
    |> assign(:exact, {ref, at})
    |> start_async(:exact, fn ->
      XY.snapshot(fn -> read_points(config, info.resolved_source, from, to, max) end)
    end)
  end

  defp source_choice(%{assigns: %{acquisition_eligible?: false}}), do: :value
  defp source_choice(%{assigns: %{user_chose_source: source}}) when source != nil, do: source
  defp source_choice(_socket), do: :auto

  @doc false
  # what a load of the plot ending at `at` (now, for nil) gives: rows
  # `{t_us, x, y, series_key}` and what the live extension starts from
  def load_points(config, at, source_choice \\ :value, max \\ @max_points)

  def load_points(config, nil, source_choice, _max) do
    effective_source = resolve_source(config, source_choice)

    # before the database: a reading stored meanwhile is then in both, and
    # skipped as one the load covered
    pending = if effective_source == :value, do: pending_reports(config), else: %{}
    # a live load ends now, by the server's clock; its statements read
    # what a node stamped ahead of it as well, as the live batches show it
    now = System.os_time(:microsecond)
    to = now + @node_clock_ahead

    # one snapshot: the writer storing between two statements would leave
    # them disagreeing (a series change, an x the points lack)
    XY.snapshot(fn ->
      {from, segment} = span(config, to, now)
      loaded = read_points(config, effective_source, from, to, @live_points)
      until = loaded.until

      Map.merge(loaded, %{
        segment: segment,
        recent_x: if(effective_source == :value, do: recent_x(config, until, to), else: []),
        unmatched:
          if(effective_source == :value, do: unmatched(config, until, to), else: %{x: [], y: []}),
        pending: pending
      })
    end)
  end

  def load_points(config, at, source_choice, max) do
    effective_source = resolve_source(config, source_choice)

    XY.snapshot(fn ->
      {from, to, holds, segment} = recorded_span(config, at)

      loaded = read_points(config, effective_source, from, to, max)

      Map.merge(loaded, %{
        segment: segment,
        holds: holds,
        origin: div(from, 1000),
        thinned?: thinned?(config, loaded, to, max)
      })
    end)
  end

  # Whether points may be missing. Cycles are thinned one by one and as they are
  # stored, which their number does not tell.
  defp thinned?(_config, %{resolved_source: :acquisition, rows: rows}, _to, _max), do: rows != []
  defp thinned?(config, %{from: from}, to, max), do: XY.more_than?(config.y, from, to, max)

  defp read_points(config, source, from, to, max) do
    rows =
      if source == :acquisition do
        # samples come in the order they were taken in, with any time stamps
        config.acquisition
        |> AcquisitionData.xy_window(from, to, max: max, positive: positive(config))
        |> Enum.sort_by(&hd/1)
      else
        XY.aligned([config.y, config.x],
          from: from,
          to: to,
          pair: config.pair,
          max: max,
          positive: positive(config)
        )
      end

    {rows, series} = with_series(config, rows, from, to)

    # live reports at or before the newest loaded point were in the load;
    # not `to`, the server's clock, which a node's clock may lag
    until =
      case List.last(rows) do
        {t, _x, _y, _key} -> t
        nil -> from
      end

    %{
      resolved_source: source,
      rows: rows,
      until: until,
      from: from,
      series_value: series_value(series),
      series_history: series
    }
  end

  # What a load for the time `at` reads (µs), and the times (ms) it holds the
  # points of: the run in force until the next one begins, or, without one, the
  # windows that end up to a quarter of their length around `at`.
  defp recorded_span(config, at) do
    time = at * 1000 + 999
    segment = config.segment && XY.segment_start(config.segment, time)
    value = with {_start, value} <- segment, do: value
    next = config.segment && XY.segment_end(config.segment, value, time)

    case segment do
      {start, _value} ->
        last = if next, do: next - 1, else: max(System.os_time(:microsecond), time)
        {start - 1, last, {div(start, 1000), last_ms(last)}, segment}

      nil ->
        margin = div(config.window_us, 4000)
        until = if next, do: min(at + margin, last_ms(next - 1)), else: at + margin
        # with a segment, a run may lie before `at`: one that ends in two values
        # at the same time is not found from there on
        since = if config.segment, do: at, else: at - margin
        {since * 1000 + 999 - config.window_us, until * 1000 + 999, {since, until}, nil}
    end
  end

  # the last ms that ends by `us`: a time takes in all of its millisecond
  defp last_ms(us), do: div(us - 999, 1000)

  defp resolve_source(%{acquisition: nil}, _choice), do: :value
  defp resolve_source(_config, :value), do: :value
  defp resolve_source(_config, :acquisition), do: :acquisition

  defp resolve_source(%{acquisition: acq}, :auto) do
    if AcquisitionData.has_data?(acq), do: :acquisition, else: :value
  end

  # from the latest change of the segment value on, or the window
  defp span(config, to, now) do
    case config.segment && XY.segment_start(config.segment, to) do
      {start, value} -> {start - 1, {start, value}}
      nil -> {now - config.window_us, nil}
    end
  end

  # the indices of the quantities on a log axis (y first, as loaded)
  defp positive(config),
    do: for({i, true} <- [{0, config.y_log}, {1, config.x_log}], do: i)

  # as-of pairing of live y readings after the newest loaded point: the x
  # readings stored from the tolerance before it on (a y not yet stored
  # may be older than the newest stored x)
  defp recent_x(%{pair: {:asof, ms}} = config, until, to),
    do: XY.recent(config.x, until - ms * 1000, to, Points.max_recent_x())

  defp recent_x(_config, _until, _to), do: []

  # exact pairing of live readings: the stored readings after the newest
  # loaded point have no stored partner (the newest pair is always kept);
  # theirs may still be in the writer
  defp unmatched(%{pair: :exact} = config, until, to) do
    %{
      x: XY.recent(config.x, until + 1, to, Points.max_recent_x()),
      y: XY.recent(config.y, until + 1, to, Points.max_recent_x())
    }
  end

  defp unmatched(_config, _until, _to), do: %{x: [], y: []}

  # what the node's writer has received but not stored, as live reports
  defp pending_reports(%{nodes: nil}), do: %{}

  defp pending_reports(config) do
    roles = for role <- [:x, :y, :series, :segment], q = config[role], q != nil, do: {role, q}

    # the quantities can be on several nodes, each with its own writer
    rows =
      roles
      |> Enum.group_by(fn {role, _} -> config.nodes[role] end, fn {_, q} -> q.parameter_id end)
      |> Enum.flat_map(fn {uuid, ids} -> NodeDBWriter.pending(uuid, Enum.uniq(ids)) end)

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
      %{loading: {nil, true, _choice}, at: nil, state: %Points{}} ->
        {:noreply, socket |> assign(loading: nil, acq_reload_pending?: false) |> flush()}

      _ ->
        {:noreply, loaded(socket, nil)}
    end
  end

  def handle_async(:exact, result, socket) do
    %{exact: {ref, at}, thinned: thinned} = socket.assigns
    socket = assign(socket, :exact, nil)

    # another run was loaded meanwhile, or the points of a time that has passed
    socket =
      if thinned != nil and thinned.ref == ref,
        do: socket |> assign(:exact_at, at) |> push_exact(at, result),
        else: socket

    {:noreply, rest(socket)}
  end

  # the series keep the keys and colours they have in the run
  defp push_exact(socket, at, {:ok, result}) do
    %{id: id, config: config, thinned: %{state: state, info: info}} = socket.assigns
    result = Map.merge(result, info)
    {_state, series} = Points.loaded(config, result.rows, result, state)
    push_event(socket, "xy-exact-#{id}", %{at: at, series: series})
  end

  # the thinned points stay
  defp push_exact(socket, _at, {:exit, reason}) do
    Logger.warning("x–y plot load for one time failed: #{inspect(reason)}")
    socket
  end

  # a historical plot: shown also when the time has moved on meanwhile, which
  # loads again where these points do not hold it
  defp loaded(%{assigns: %{loading: {at, _keep, _choice}}} = socket, result) when at != nil do
    socket =
      case result do
        nil ->
          assign(socket, data: %{series: [], failed: true}, holds: nil, run: nil, thinned: nil)

        result ->
          put_recorded(socket, at, result)
      end

    socket =
      socket
      |> assign(loading: nil, loaded_at: System.monotonic_time(:millisecond))
      |> flush()

    %{at: current, id: id, passing: passing} = socket.assigns

    cond do
      current != at and not holds?(socket) ->
        follow(socket, current)

      passing != nil ->
        send_update_after(__MODULE__, [id: id, settled: passing], @settled_ms)
        socket

      true ->
        rest(socket)
    end
  end

  # shows what was loaded, then the readings not yet stored and the live
  # reports that came meanwhile
  defp loaded(socket, result) do
    {at, keep, _choice} = socket.assigns.loading
    config = socket.assigns.config

    {state, data, data_source} =
      case result do
        nil ->
          {nil, %{series: [], failed: true}, socket.assigns.data_source}

        result ->
          previous = if keep, do: socket.assigns.state
          {state, series} = Points.loaded(config, result.rows, result, previous)
          {state, %{series: series, keep: keep}, result.resolved_source}
      end

    queued =
      if state && at == nil && data_source == :value,
        do: [result.pending | socket.assigns.queued],
        else: []

    failed_at = if state, do: nil, else: socket.assigns.failed_at

    reload_again? =
      socket.assigns.acq_reload_pending? and at == nil and data_source == :acquisition

    socket =
      socket
      |> assign(
        loading: nil,
        state: state,
        data: data,
        data_source: data_source,
        queued: queued,
        failed_at: failed_at,
        acq_reload_pending?: false
      )
      |> flush()

    if reload_again?, do: load(socket, nil, true), else: socket
  end

  defp put_recorded(socket, at, result) do
    %{config: config, run: before} = socket.assigns
    {state, series} = Points.loaded(config, result.rows, result)
    {from, to} = result.holds
    # the view stays as the user zoomed it while it is about the same thing
    run = {result.segment, result.resolved_source}

    recorded = %{
      from: from,
      to: to,
      at: at,
      origin: result.origin,
      window: if(result.segment == nil, do: div(config.window_us, 1000)),
      colours: Points.colours()
    }

    assign(socket,
      data: %{series: series, keep: run == before, recorded: recorded},
      data_source: result.resolved_source,
      holds: result.holds,
      run: run,
      thinned:
        if(result.thinned?,
          do: %{
            ref: make_ref(),
            state: state,
            info: Map.take(result, [:segment, :resolved_source, :origin, :from])
          }
        ),
      exact_at: nil,
      failed_at: nil
    )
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
      _ -> {:noreply, socket |> flush() |> rest()}
    end
  end

  def handle_event("set-data-source", %{"source" => source}, socket)
      when source in ["acquisition", "value"] do
    if socket.assigns.acquisition_eligible? do
      new_source = String.to_existing_atom(source)

      if new_source == socket.assigns.data_source and
           socket.assigns.user_chose_source == new_source do
        {:noreply, socket}
      else
        socket =
          socket
          |> cancel_async(:load)
          |> assign(
            data_source: new_source,
            user_chose_source: new_source,
            state: nil,
            data: nil,
            queued: [],
            failed_at: nil,
            holds: nil,
            run: nil,
            thinned: nil,
            acq_reload_pending?: false
          )
          |> load(socket.assigns.at, false)

        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("set-data-source", _params, socket), do: {:noreply, socket}

  defp source_btn_class(true), do: "bg-base-300 text-base-content font-semibold"
  defp source_btn_class(false), do: "text-muted hover:text-base-content hover:bg-base-200"

  # the points go out once; they are not kept after
  # The chosen time may have moved on within the points since they were loaded,
  # before the browser listened: they are shown for the time it is by now.
  defp push_data(%{assigns: %{data: %{recorded: %{at: loaded}} = data, at: at}} = socket)
       when at != loaded do
    data = if holds?(socket), do: put_in(data.recorded.at, at), else: data
    push_loaded(socket, data)
  end

  defp push_data(%{assigns: %{data: %{} = data}} = socket), do: push_loaded(socket, data)

  defp push_data(socket), do: socket

  defp push_loaded(socket, data),
    do: socket |> push_event("xy-data-#{socket.assigns.id}", data) |> assign(:data, nil)

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="XYChart"
      data-x-name={@names.x}
      data-x-unit={@units.x}
      data-x-scale={@scales.x}
      data-y-name={@names.y}
      data-y-unit={@units.y}
      data-y-scale={@scales.y}
      class="relative"
      style={"height: calc(#{@height}px * var(--plot-grow, 1))"}
      role="img"
      aria-label={"#{@names.y} against #{@names.x}"}
    >
      <.offline_mark :if={@offline} offline={@offline} class="absolute top-1 left-1 z-10" />
      <div
        :if={@acquisition_eligible?}
        id={"data-source-#{@id}"}
        role="group"
        aria-label="Data source"
        class="absolute top-1 right-1 z-10 flex rounded border border-line bg-base-100/90 p-0.5 backdrop-blur-xs"
      >
        <button
          :for={{source, label, tip} <- data_sources()}
          id={"#{@id}-source-#{source}"}
          title={tip}
          type="button"
          aria-pressed={to_string(@data_source == source)}
          class={[
            "rounded px-1.5 py-0.5 text-[11px] transition-colors",
            source_btn_class(@data_source == source)
          ]}
          phx-click={JS.push("set-data-source", value: %{source: source}, target: @myself)}
        >
          {label}
        </button>
      </div>
      <div id={"#{@id}-stage"} phx-update="ignore" class="absolute inset-0">
        <div data-role="chart" class="absolute inset-0"></div>
        <div
          data-role="empty"
          class="absolute inset-0 grid place-items-center text-sm text-muted pointer-events-none"
        >
          No paired readings
        </div>
      </div>
    </div>
    """
  end

  @doc "The data sources a plot of acquisition data switches between: {source, label, tooltip}."
  def data_sources do
    [
      {:acquisition, "Acquisition",
       "The data recorded during each acquisition cycle, as the controller reported it"},
      {:value, "Value", "The value readings recorded continuously, cycle or not"}
    ]
  end
end
