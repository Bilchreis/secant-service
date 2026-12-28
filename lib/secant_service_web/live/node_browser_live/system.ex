defmodule SecantServiceWeb.NodeBrowserLive.System do
  @moduledoc """
  The historical view of a SECoP system: the matched view's body, read-only,
  as it was at a chosen time, with a timeline to scrub and play back.

  It shows a system of one recorded session, or a run of a system spread over
  several nodes. What differs between the two is in their
  `SecantServiceWeb.SystemView.History.Source`: what the timeline spans, how
  the state at a time is read, and the addresses.

  ## State at a time

  Each parameter the view reads shows its last reading at or before the
  chosen time (`SecantService.SecNodes.latest_readings/2`), one query per
  time. The page keeps `wanted` (the time asked for), `shown` (the time of
  the state on screen) and `reading` (the time being read, or nil): only one
  read runs at a time, every finished read is shown, and the next read is
  always for the newest `wanted`. A slow database lowers the frame rate while
  scrubbing or playing, but the view keeps moving and ends at the last time
  asked for. A failed read starts nothing unless `wanted` has moved on, so a
  broken database causes no retry loop. A read gives the view together with
  its values, so what is on screen is always of one time.

  The subsystem menu is built from what was recorded then too, and leads to
  the other systems at the time on screen. A run can have times without a view, when its nodes did not fit together or
  a required one was not there. The page then says why in place of the body.

  ## Playback

  At 1×, 10×, 60× or 600×, a tick every 250 ms moves the time to
  `History.advance(at0, speed × elapsed, gaps)` on the monotonic clock: it
  walks recorded time only, skipping gaps, and never moves back. Scrubbing
  while playing continues from the new time. The chosen time is kept in the
  address (`?at=`) when scrubbing or playback stops.

  ## Lanes

  The nodes of a run can be shown as lanes over the timeline, worked out only
  while they are. That is kept in the address (`?nodes=open`), since another
  run is opened as a page of its own. During playback the address follows once
  that stops.

  ## Back to live

  While the node of the session is connected (in this or a later session), or
  any node of the distributed system, the header links to the live view,
  following the changes of that.

  The reader, the clock and the tick interval can be replaced for tests
  (`:system_view_history_reader`, `:system_view_spans_reader`,
  `:system_view_clock`, `:system_view_tick_ms`).
  """
  use SecantServiceWeb, :live_view

  require Logger

  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.SessionInterval
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.History.Run
  alias SecantServiceWeb.SystemView.History.Session
  alias SecantServiceWeb.SystemView.History.Trends
  alias SecantServiceWeb.SystemView.Pages
  alias SecantServiceWeb.SystemViewComponents.SystemNav, as: Nav

  import SecantServiceWeb.SessionInterval.Bar
  import SecantServiceWeb.SystemView.Runs.Components
  import SecantServiceWeb.SystemView.Timeline
  import SecantServiceWeb.SystemViewComponents.Pages
  import SecantServiceWeb.SystemViewComponents.Screen

  @speeds [1, 10, 60, 600]

  @impl true
  def mount(params, _session, socket) do
    page = page(socket.assigns.live_action, params)

    socket =
      socket
      |> assign(:page_title, page["local_name"] || page["path"])
      |> assign(:params, page)
      |> assign(:speeds, @speeds)
      |> assign(:speed, 60)
      |> assign(:playing, nil)
      |> assign(:interval, nil)
      |> assign(:reading, nil)
      |> assign(:trends, %Trends{})
      |> assign(:source, nil)
      |> assign(:live, nil)
      |> assign(:lacking, nil)
      |> assign(:back, nil)
      # nil while they are not shown
      |> assign(:lanes, nil)
      |> assign(:wanted_page, Pages.wanted(params))

    if connected?(socket),
      do:
        Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.system_definitions())

    {:ok, open(socket, params)}
  end

  # what names the page: the parts of its address that belong to its route,
  # and none that a query adds
  defp page(:show, params), do: Map.take(params, ["uuid", "local_name"])
  defp page(:distributed, params), do: Map.take(params, ["path"])

  defp open(socket, params) do
    source = if socket.assigns.live_action == :distributed, do: Run, else: Session

    case source.open(params) do
      {:ok, %{source: source} = opened} ->
        # followed first, so that no change falls in between
        if connected?(socket), do: source.__struct__.follow(source)

        socket
        |> assign(:status, :ok)
        |> assign(:source, source)
        |> assign(:back, opened.back)
        |> assign(:range, opened.range)
        |> assign(:live, source.__struct__.live(source))
        |> assign(:wanted, opened.at)
        |> put_interval(nil)
        |> show(opened.at, opened.view, opened.readings)

      {:error, status, known} ->
        assign(socket, status: status, lacking: known[:lacking], back: known[:back])
    end
  end

  # the view at the time `t`, with its values
  defp show(socket, t, view, readings) do
    values = History.values(readings, view.slots)
    # the next read starts from what this one found
    view = Map.put(view, :known, {t, readings})

    socket
    |> assign(:shown, t)
    |> assign(:view, view)
    |> assign(Map.take(view, [:match, :pages, :reason, :away, :entry]))
    |> assign(:sys, view.sys && %{view.sys | values: values, at: t})
  end

  # The browser's back and forward can bring the address of another run, or of
  # another system's history: opened anew, as from a link.
  @impl true
  def handle_params(params, _uri, socket) do
    page = page(socket.assigns.live_action, params)

    if page == socket.assigns.params and covers?(socket.assigns, params) do
      {:noreply, socket |> assign(:wanted_page, Pages.wanted(params)) |> choose(params)}
    else
      query =
        for key <- ["at", "from", "to", "nodes", "page"], value = params[key], do: {key, value}

      {:noreply, push_navigate(socket, to: page_path(page, query), replace: true)}
    end
  end

  defp covers?(%{status: :ok, source: source}, params),
    do: source.__struct__.covers?(source, params)

  defp covers?(_assigns, _params), do: true

  # Playback is ahead of the address, which follows when it stops: only a tab
  # is chosen meanwhile.
  defp choose(%{assigns: %{playing: %{}}} = socket, _params), do: socket

  # the interval first, then the time inside it
  defp choose(%{assigns: %{status: :ok}} = socket, params) do
    %{range: range, wanted: wanted} = socket.assigns
    {interval, t} = History.choice(params, range)
    # an address without a time is one of the end, as when it is opened
    t = t || range.end
    socket = socket |> put_interval(interval) |> show_lanes(params["nodes"] == "open")
    if t == wanted, do: socket, else: request(socket, t)
  end

  defp choose(socket, _params), do: socket

  defp show_lanes(%{assigns: %{lanes: lanes}} = socket, show?) when show? == (lanes != nil),
    do: socket

  defp show_lanes(socket, show?), do: assign(socket, :lanes, if(show?, do: lay_lanes(socket)))

  defp lay_lanes(%{assigns: %{source: source, range: range, interval: interval}}),
    do: source.__struct__.lanes(source, range, interval)

  # the interval, and the track laid out for it
  defp put_interval(%{assigns: %{track: _, interval: interval}} = socket, interval), do: socket

  defp put_interval(socket, interval) do
    %{source: source, range: range} = socket.assigns
    track = source.__struct__.layout(source, range, interval)

    whole =
      case socket.assigns do
        %{whole: whole} -> whole
        _ when interval == nil -> track
        _ -> source.__struct__.layout(source, range, nil)
      end

    socket = assign(socket, interval: interval, whole: whole, track: track)
    if socket.assigns.lanes, do: assign(socket, :lanes, lay_lanes(socket)), else: socket
  end

  defp page_path(page, query \\ [])
  defp page_path(%{"path" => path}, query), do: SystemNav.history_path(path, query)

  defp page_path(%{"uuid" => uuid, "local_name" => name}, query),
    do: ~p"/browse/node/#{uuid}/systems/#{name}?#{query}"

  ## Reading states

  defp request(socket, t) do
    socket = assign(socket, :wanted, t)
    if socket.assigns.reading == nil, do: start_read(socket, t), else: socket
  end

  defp start_read(socket, t) do
    %{source: source, view: view} = socket.assigns

    socket
    |> assign(:reading, t)
    |> start_async(:state, source.__struct__.read(source, view, t))
  end

  @impl true
  def handle_async(:state, {:ok, result}, socket) do
    %{reading: t, source: source, view: view} = socket.assigns
    {view, readings} = source.__struct__.shown(view, result)

    # the view's plots mark the shown time and follow it (`sv_plot`)
    socket =
      socket
      |> show(t, view, readings)
      |> assign(:reading, nil)
      |> push_event("sv-cursor", %{at: t})

    {:noreply, continue_reading(socket, t)}
  end

  def handle_async(:state, {:exit, _reason}, socket) do
    %{reading: failed, wanted: wanted, shown: shown} = socket.assigns

    # charts that moved ahead by themselves return to the state that is shown
    socket =
      if wanted == failed, do: push_event(socket, "sv-cursor", %{at: shown}), else: socket

    {:noreply, socket |> assign(:reading, nil) |> continue_reading(failed)}
  end

  def handle_async(:trends, result, socket) do
    stretch =
      case result do
        {:ok, stretch} ->
          stretch

        {:exit, reason} ->
          Logger.warning("system history: could not load the trends: #{inspect(reason)}")
          nil
      end

    {:noreply, update(socket, :trends, &Trends.loaded(&1, stretch))}
  end

  defp continue_reading(socket, done) do
    wanted = socket.assigns.wanted
    if wanted != done, do: start_read(socket, wanted), else: socket
  end

  ## Timeline and playback

  # a page without a timeline (no view, nothing recorded) takes no timeline
  # events, whatever a browser sends
  @impl true
  def handle_event(_event, _params, %{assigns: %{status: status}} = socket) when status != :ok,
    do: {:noreply, socket}

  def handle_event("scrub", %{"at" => at}, socket) when is_integer(at) do
    t = History.clamp(at, shown_range(socket))
    {:noreply, socket |> rebase(t) |> request(t)}
  end

  def handle_event("scrub_end", %{"at" => at}, socket) when is_integer(at) do
    t = History.clamp(at, shown_range(socket))
    socket = socket |> rebase(t) |> request(t)
    {:noreply, if(socket.assigns.playing, do: socket, else: patch_at(socket))}
  end

  # the session bar moved the interval: the cursor comes along when it is
  # left outside, and the address follows once the gesture ends
  def handle_event(event, %{"from" => from, "to" => to}, socket)
      when event in ["interval", "interval_end"] and is_integer(from) and is_integer(to) do
    socket = put_interval(socket, SessionInterval.clamp({from, to}, socket.assigns.range))
    %{start: lo, end: hi} = shown_range(socket)
    wanted = socket.assigns.wanted
    t = wanted |> max(lo) |> min(hi)
    socket = if t == wanted, do: socket, else: socket |> rebase(t) |> request(t)

    {:noreply,
     if(event == "interval_end" and !socket.assigns.playing, do: patch_at(socket), else: socket)}
  end

  # from the end of the session, play from the start of what is shown
  def handle_event("play", _params, socket) do
    %{range: range, wanted: wanted} = socket.assigns
    at0 = if wanted >= range.end, do: shown_range(socket).start, else: wanted
    # a new token per play: ticks of an earlier play still on their way are
    # ignored, so pausing and playing again runs one chain of ticks
    token = make_ref()

    socket =
      socket
      |> assign(:playing, %{at0: at0, t0: clock().(), token: token})
      |> request(at0)

    schedule_tick(token)
    {:noreply, socket}
  end

  def handle_event("pause", _params, socket),
    do: {:noreply, socket |> assign(:playing, nil) |> patch_at()}

  def handle_event("speed", %{"speed" => speed}, socket) when is_binary(speed) do
    case Integer.parse(to_string(speed)) do
      {speed, ""} when speed in @speeds ->
        {:noreply, socket |> rebase(socket.assigns.wanted) |> assign(:speed, speed)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_lanes", _params, socket) do
    socket = show_lanes(socket, socket.assigns.lanes == nil)
    {:noreply, if(socket.assigns.playing, do: socket, else: patch_at(socket))}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # playing on from a new time keeps the speed
  defp rebase(%{assigns: %{playing: nil}} = socket, _t), do: socket

  defp rebase(socket, t),
    do: assign(socket, :playing, %{socket.assigns.playing | at0: t, t0: clock().()})

  @impl true
  def handle_info({:tick, token}, %{assigns: %{playing: %{token: token}}} = socket) do
    %{playing: %{at0: at0, t0: t0}, speed: speed, range: range} = socket.assigns
    target = History.advance(at0, speed * (clock().() - t0), range.gaps)

    if target >= range.end do
      {:noreply,
       socket |> assign(:playing, nil) |> follow(range.end) |> request(range.end) |> patch_at()}
    else
      schedule_tick(token)
      {:noreply, socket |> follow(target) |> request(target)}
    end
  end

  def handle_info({:sv_trend, id, params}, socket),
    do: {:noreply, update(socket, :trends, &Trends.want(&1, id, params))}

  def handle_info(:load_trends, %{assigns: %{status: :ok}} = socket) do
    {trends, load} = Trends.start(socket.assigns.trends, socket.assigns.shown)
    socket = assign(socket, :trends, trends)
    {:noreply, if(load, do: start_async(socket, :trends, load), else: socket)}
  end

  # a tick of a play that was paused or replaced
  def handle_info({:tick, _token}, socket), do: {:noreply, socket}

  # new system definitions: re-mount in place, at the current time
  # until then the pages come from the new code too: a closure of the old
  # one fails once a second load purges it
  def handle_info({:system_definitions, _generation}, %{assigns: %{status: :ok}} = socket) do
    %{match: match} = socket.assigns

    {:noreply,
     socket
     |> assign(:pages, match && Systems.view_pages(match))
     |> push_navigate(to: current_path(socket.assigns), replace: true)}
  end

  def handle_info({:system_definitions, _generation}, socket) do
    %{params: page, wanted_page: wanted} = socket.assigns
    {:noreply, push_navigate(socket, to: page_path(page, Pages.query(wanted)), replace: true)}
  end

  # a node connected or disconnected: the link to the live view follows
  def handle_info(message, %{assigns: %{source: %module{} = source, live: live}} = socket),
    do: {:noreply, assign(socket, :live, module.live(source, message, live))}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp patch_at(socket),
    do: push_patch(socket, to: current_path(socket.assigns), replace: true)

  defp current_path(%{params: page, wanted: wanted, interval: interval, lanes: lanes} = assigns) do
    query = state_query(wanted, interval, lanes) ++ Pages.query(assigns.wanted_page)
    page_path(page, query)
  end

  # what the address of the view has besides its page
  defp state_query(wanted, interval, lanes),
    do: [at: History.iso(wanted)] ++ SessionInterval.query(interval) ++ lanes_query(lanes)

  defp live_path(live, nil), do: live
  defp live_path(live, page), do: live <> "?" <> URI.encode_query(page: page)

  # the assembled history of a system, with the page if it is the one on screen
  defp distributed_path(root, params, shown, page) do
    page = if root == params["local_name"], do: page
    SystemNav.history_path(root, [at: History.iso(shown)] ++ Pages.query(page))
  end

  defp lanes_query(nil), do: []
  defp lanes_query(_lanes), do: [nodes: "open"]

  # The same for the time on screen. The interval can be ahead of that, while
  # a read is on its way: it would move the time.
  defp shown_query(shown, interval, lanes) do
    interval = if SessionInterval.member?(interval, shown), do: interval
    state_query(shown, interval, lanes)
  end

  # Of the tabs: the time asked for, unless it plays, where that runs ahead of
  # what was on screen when a tab was chosen.
  defp tabs_query(nil, _shown, wanted, interval, lanes), do: state_query(wanted, interval, lanes)

  defp tabs_query(_playing, shown, _wanted, interval, lanes),
    do: shown_query(shown, interval, lanes)

  # the history of another system at the time on screen
  defp subsystem_path(page, shown, interval, lanes) do
    query = shown_query(shown, interval, lanes)
    key = if page["path"], do: "path", else: "local_name"
    fn name -> page |> Map.put(key, name) |> page_path(query) end
  end

  # playback carried the time past the interval: the interval moves to start
  # there, keeping its width, inside the session
  defp follow(%{assigns: %{interval: {from, to}, range: range}} = socket, t) when t > to do
    start = min(t, range.end - (to - from))
    put_interval(socket, {start, start + (to - from)})
  end

  defp follow(socket, _t), do: socket

  # the part of the range that the detail track shows
  defp shown_range(%{assigns: %{interval: interval, range: range}}),
    do: History.bounds(interval, range)

  defp schedule_tick(token), do: Process.send_after(self(), {:tick, token}, tick_ms())

  defp clock,
    do:
      Application.get_env(:secant_service, :system_view_clock, fn ->
        System.monotonic_time(:millisecond)
      end)

  defp tick_ms, do: Application.get_env(:secant_service, :system_view_tick_ms, 250)

  ## Rendering

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:browse}>
      <:actions>
        <.link
          :if={@live_action == :show}
          navigate={~p"/browse/node/#{@params["uuid"]}?#{SessionInterval.query(@interval)}"}
          class="btn btn-sm sc-surface border font-medium text-base-content hover:border-[var(--sc-line-strong)]"
          id="back-to-session"
        >
          <.icon name="hero-arrow-left-micro" class="size-4 text-muted" /> Recording
        </.link>
        <.link
          navigate={RecordedSystems.path(@back)}
          class="btn btn-sm sc-surface border font-medium text-base-content hover:border-[var(--sc-line-strong)]"
          id="back-to-systems"
        >
          <.icon name="hero-arrow-left-micro" class="size-4 text-muted" /> Recorded systems
        </.link>
      </:actions>

      <%= if @status == :ok do %>
        <div class="sv-page sv-page-history" id="system-history">
          <div class="sv-column">
            <%!-- the header and the timeline, kept in view below the top bar
                however far the body scrolls --%>
            <div
              id="history-controls"
              phx-hook="ViewBars"
              class="sticky top-[var(--app-bar-h,0px)] z-20 -mt-2 flex flex-col gap-2 bg-base-200 pt-2"
            >
              <header class="sc-panel-elevated flex flex-col gap-1.5 rounded-box border px-3.5 py-2">
                <div class="flex flex-wrap items-center gap-x-2.5 gap-y-1.5 xl:flex-nowrap">
                  <h1
                    class="min-w-24 truncate text-[15px] font-bold tracking-tight text-base-content"
                    title={@params["local_name"] || @params["path"]}
                  >
                    {@params["local_name"] || @params["path"]}
                  </h1>
                  <span
                    :if={@match}
                    class="sc-dev-inline min-w-0 truncate rounded-field border border-line bg-base-200 px-1.5 py-0.5 font-mono text-[10px] text-muted"
                    title={"#{@match.system}:#{@match.version}"}
                  >
                    {@match.system}:{@match.version}
                  </span>
                  <Nav.subsystem_menu
                    entry={@entry}
                    local_name={@params["local_name"] || @params["path"]}
                    path={subsystem_path(@params, @shown, @interval, @lanes)}
                    nodes={Map.get(@source, :nodes)}
                  />
                  <.header_description text={@match && @match.description} />
                  <%= if @live_action == :distributed do %>
                    <.runs_nav
                      source={@source}
                      query={lanes_query(@lanes) ++ Pages.query(@wanted_page)}
                    />
                  <% else %>
                    <span
                      class="min-w-0 truncate font-mono text-xs text-muted"
                      title={@source.equipment_id}
                    >
                      {@source.equipment_id} · recording
                    </span>
                    <.link
                      :for={{root, nodes} <- @source.roots}
                      data-open-distributed={root}
                      navigate={distributed_path(root, @params, @shown, @wanted_page)}
                      class="btn btn-xs btn-primary btn-outline shrink-0"
                      title="Other nodes provided parts of this system: open its history with all of them"
                    >
                      <.system_icon nodes={nodes} /> All nodes of {root}
                    </.link>
                  <% end %>
                  <.link
                    :if={@live}
                    id="open-live"
                    navigate={live_path(@live, @wanted_page)}
                    class="btn btn-xs btn-ghost shrink-0 font-medium text-muted hover:text-base-content"
                  >
                    <.icon name="hero-signal-micro" class="size-3.5 text-st-idle" /> Live
                  </.link>
                  <.screen_buttons />
                </div>
                <.page_tabs
                  :if={@pages}
                  pages={@pages}
                  sys={@sys}
                  wanted={@wanted_page}
                  base={page_path(@params)}
                  query={tabs_query(@playing, @shown, @wanted, @interval, @lanes)}
                />
              </header>

              <section class="sc-surface flex flex-col gap-2 rounded-box border px-3.5 py-2.5">
                <div class="flex flex-wrap items-center gap-2">
                  <button
                    :if={!@playing}
                    id="history-play"
                    type="button"
                    class="btn btn-sm btn-primary"
                    phx-click="play"
                  >
                    <.icon name="hero-play-micro" class="size-4" /> Play
                  </button>
                  <button
                    :if={@playing}
                    id="history-pause"
                    type="button"
                    class="btn btn-sm btn-primary btn-outline"
                    phx-click="pause"
                  >
                    <.icon name="hero-pause-micro" class="size-4" /> Pause
                  </button>
                  <div class="join" id="history-speeds">
                    <button
                      :for={speed <- @speeds}
                      type="button"
                      id={"history-speed-#{speed}"}
                      aria-pressed={to_string(speed == @speed)}
                      class={["btn btn-xs join-item", speed == @speed && "btn-active"]}
                      phx-click="speed"
                      phx-value-speed={speed}
                    >
                      {speed}×
                    </button>
                  </div>
                  <button
                    :if={@live_action == :distributed}
                    id="history-lanes-toggle"
                    type="button"
                    class="btn btn-xs btn-ghost font-normal"
                    phx-click="toggle_lanes"
                    aria-expanded={to_string(@lanes != nil)}
                    aria-controls={@lanes && "history-lanes"}
                    title="When each node of this run was recorded"
                  >
                    <span class={["flex transition-transform", @lanes && "rotate-90"]}>
                      <.icon name="hero-chevron-right-micro" class="size-4" />
                    </span>
                    {nodes(length(@source.run.nodes))}
                  </button>
                  <span class="flex-1"></span>
                  <span
                    :if={History.in_gap?(@range.gaps, @shown)}
                    id="history-not-recorded"
                    class="badge badge-sm badge-warning badge-soft"
                  >
                    not recorded at this time
                  </span>
                  <span
                    :if={@reading}
                    class="loading loading-spinner loading-xs text-muted"
                    aria-label="loading"
                  ></span>
                  <.local_time
                    id="history-at"
                    at={@shown}
                    precision={:millisecond}
                    class="font-mono text-xs text-muted"
                  />
                </div>
                <.bar
                  id="history-interval"
                  mode="system"
                  range={@whole}
                  interval={@interval}
                  at={@shown}
                />
                <.lanes
                  :if={@lanes not in [nil, []]}
                  lanes={@lanes}
                  range={@track}
                  at={@shown}
                />
                <.timeline
                  id="history-timeline"
                  range={@track}
                  at={@shown}
                  in_gap={History.in_gap?(@range.gaps, @shown)}
                />
                <p
                  :if={@live_action == :distributed}
                  id="history-plots-note"
                  class="text-[11px] text-muted"
                >
                  Plots end with the recording they are of.
                </p>
              </section>
              <%!-- they come and go with the time: below the timeline, which
                    must not move while it is dragged --%>
              <div class="hidden flex-wrap items-center gap-x-3 gap-y-1 has-[*]:flex">
                <Nav.missing_parts :if={@sys} sys={@sys} />
                <.away nodes={@away} />
              </div>
            </div>

            <div id="history-body">
              <%= if @pages do %>
                <.view_pages pages={@pages} sys={@sys} wanted={@wanted_page} />
              <% else %>
                <section class="rounded-box border border-line bg-base-100 p-4">
                  <.no_view reason={@reason} />
                </section>
              <% end %>
            </div>
          </div>
        </div>
      <% else %>
        <div
          id="system-unavailable"
          class="mx-auto mt-16 max-w-xl rounded-box border border-line bg-base-100 p-6 text-center"
        >
          <p class="font-semibold">
            {unavailable_title(@status, @params["local_name"] || @params["path"])}
          </p>
          <%= if @status == :no_view and @lacking do %>
            <Nav.lacking lacking={@lacking} nobody="which this recording does not have" />
          <% else %>
            <p class="mt-1 text-sm text-muted">{unavailable_text(@status)}</p>
          <% end %>
          <.link
            :if={@live_action == :show}
            navigate={~p"/browse/node/#{@params["uuid"]}"}
            class="btn btn-sm btn-ghost mt-3"
          >
            Back to the recording
          </.link>
          <.link navigate={RecordedSystems.path(@back)} class="btn btn-sm btn-ghost mt-3">
            Recorded systems
          </.link>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  defp unavailable_title(:nothing_recorded, _name), do: "Nothing was recorded"
  defp unavailable_title(:not_found, _name), do: "Recording not found"

  defp unavailable_title(:unknown_system, name),
    do: "There is no distributed system #{DistributedSystems.root(name)}"

  defp unavailable_title(:never_recorded, name),
    do: "#{DistributedSystems.root(name)} has no recording"

  defp unavailable_title(:unreadable, _name), do: "The recording could not be read"
  defp unavailable_title(_status, name), do: "No view for #{name}"

  defp unavailable_text(:nothing_recorded),
    do: "This recording has no recorded time and no readings of the view's parameters."

  defp unavailable_text(:not_found), do: "It may have been deleted from the trash."

  defp unavailable_text(:unknown_system),
    do: "A system is remembered once two nodes have declared parts of it, until it is forgotten."

  defp unavailable_text(:never_recorded),
    do: "Its nodes' recordings were deleted or are in the trash."

  defp unavailable_text(:unreadable), do: "The database did not answer; try again shortly."

  defp unavailable_text(_status),
    do: "The recording does not declare this system, or no system definition gives it a view."
end
