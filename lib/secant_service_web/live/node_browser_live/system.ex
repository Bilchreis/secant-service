defmodule SecantServiceWeb.NodeBrowserLive.System do
  @moduledoc """
  The historical view of one SECoP system of a recorded session: the matched
  view's body, read-only, as it was at a chosen time, with a timeline to
  scrub and play back.

  ## State at a time

  Each parameter the view reads shows its last reading at or before the
  chosen time (`SecantService.SecNodes.latest_readings/2`), one query per
  time. The page keeps `wanted` (the time asked for), `shown` (the time of
  the state on screen) and `reading` (the time being read, or nil): only one
  read runs at a time, every finished read is shown, and the next read is
  always for the newest `wanted`. A slow database lowers the frame rate while
  scrubbing or playing, but the view keeps moving and ends at the last time
  asked for. A failed read starts nothing unless `wanted` has moved on, so a
  broken database causes no retry loop.

  ## Playback

  At 1×, 10×, 60× or 600×, a tick every 250 ms moves the time to
  `History.advance(at0, speed × elapsed, gaps)` on the monotonic clock: it
  walks recorded time only, skipping gaps, and never moves back. Scrubbing
  while playing continues from the new time. The chosen time is kept in the
  address (`?at=`) when scrubbing or playback stops.

  ## Back to live

  While the node of the session is connected (in this or a later session),
  the header links to the live view of the system, following the client's
  state changes.

  The reader, the clock and the tick interval can be replaced for tests
  (`:system_view_history_reader`, `:system_view_spans_reader`,
  `:system_view_clock`, `:system_view_tick_ms`).
  """
  use SecantServiceWeb, :live_view

  require Logger

  alias SecantService.PlotDB.Gaps
  alias SecantService.SecNodes
  alias SecantServiceWeb.SessionInterval
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.History.Trends

  import SecantServiceWeb.SessionInterval.Bar
  import SecantServiceWeb.SystemView.Timeline

  @speeds [1, 10, 60, 600]

  @impl true
  def mount(%{"uuid" => uuid, "local_name" => local_name}, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.system_definitions())
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "state_change")
    end

    socket =
      socket
      |> assign(:page_title, local_name)
      |> assign(:uuid, uuid)
      |> assign(:local_name, local_name)
      |> assign(:speeds, @speeds)
      |> assign(:speed, 60)
      |> assign(:playing, nil)
      |> assign(:interval, nil)
      |> assign(:reading, nil)
      |> assign(:live_address, nil)
      |> assign(:live, false)
      |> assign(:trends, %Trends{})
      |> assign(:known, nil)

    {:ok, socket |> load() |> load_live()}
  end

  defp load(socket) do
    %{uuid: uuid, local_name: local_name} = socket.assigns

    with {:ok, node} <- SecNodes.get_sec_node(uuid),
         {:node, match} when match != nil <- {:node, Systems.view(node, local_name)},
         {:spans, {:ok, spans}} <- {:spans, spans_reader().(uuid)} do
      slots = slots(match)
      ids = Enum.map(slots, fn {_role, parameter} -> parameter.id end) |> Enum.uniq()
      last = SecNodes.latest_readings(ids)

      covered = Gaps.from_spans(spans, System.os_time(:millisecond))

      first_ms =
        case covered do
          {nil, _} -> ids |> SecNodes.first_readings() |> newest_or_oldest(&Enum.min/1)
          _ -> nil
        end

      range = History.range(covered, first_ms, newest_or_oldest(last, &Enum.max/1))

      sys = %{
        Context.new(match, node, mode: :historical)
        | values: History.values(last, slots),
          at: if(range != :nothing, do: range.end),
          span: if(range != :nothing, do: {range.start, range.end})
      }

      socket
      |> assign(:status, if(range == :nothing, do: :nothing_recorded, else: :ok))
      |> assign(:node, node)
      |> assign(:match, match)
      |> assign(:body, Systems.view_body(match))
      |> assign(:slots, slots)
      |> assign(:ids, ids)
      |> assign(:range, range)
      |> assign(:sys, sys)
      |> assign(:wanted, if(range != :nothing, do: range.end))
      |> assign(:shown, if(range != :nothing, do: range.end))
      |> assign(:known, if(range != :nothing, do: {range.end, last}))
    else
      {:spans, error} ->
        Logger.warning("system history: could not read the recording spans: #{inspect(error)}")

        socket
        |> assign(:status, :unreadable)
        |> assign(:node, nil)
        |> assign(:match, nil)
        |> assign(:body, nil)

      {:node, nil} ->
        socket
        |> assign(:status, :no_view)
        |> assign(:node, nil)
        |> assign(:match, nil)
        |> assign(:body, nil)

      _ ->
        socket
        |> assign(:status, :not_found)
        |> assign(:node, nil)
        |> assign(:match, nil)
        |> assign(:body, nil)
    end
  end

  defp slots(match) do
    for {role, params} <- match.reads,
        module = Map.fetch!(match.modules, role),
        name <- params,
        parameter = Enum.find(module.parameters, &(&1.name == name)),
        parameter != nil,
        do: {role, parameter}
  end

  defp newest_or_oldest(readings, _pick) when map_size(readings) == 0, do: nil

  defp newest_or_oldest(readings, pick),
    do:
      readings
      |> Map.values()
      |> Enum.map(&DateTime.to_unix(&1.timestamp, :millisecond))
      |> pick.()

  @impl true
  # the interval first, then the time inside it: without a time, an interval
  # in the address puts the cursor at its end
  def handle_params(params, _uri, %{assigns: %{status: :ok}} = socket) do
    interval = SessionInterval.parse(params, socket.assigns.range)
    socket = assign(socket, :interval, interval)

    t =
      case {params["at"], interval} do
        {nil, nil} -> nil
        {nil, {_from, to}} -> to
        {at, _interval} -> History.clamp(at, shown_range(socket))
      end

    {:noreply, if(t == nil or t == socket.assigns.wanted, do: socket, else: request(socket, t))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  ## Reading states

  defp request(socket, t) do
    socket = assign(socket, :wanted, t)
    if socket.assigns.reading == nil, do: start_read(socket, t), else: socket
  end

  defp start_read(socket, t) do
    ids = socket.assigns.ids
    reader = reader(socket.assigns.known)

    socket
    |> assign(:reading, t)
    |> start_async(:state, fn -> reader.(ids, History.end_of_ms(t)) end)
  end

  @impl true
  def handle_async(:state, {:ok, readings}, socket) do
    %{reading: t, sys: sys, slots: slots} = socket.assigns

    # the view's plots mark the shown time and follow it (`sv_plot`)
    socket =
      socket
      |> assign(:sys, %{sys | values: History.values(readings, slots), at: t})
      |> assign(:shown, t)
      |> assign(:known, {t, readings})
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
    socket = assign(socket, :interval, SessionInterval.clamp({from, to}, socket.assigns.range))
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
  # until then the body comes from the new code too: a closure of the old
  # one fails once a second load purges it
  def handle_info({:system_definitions, _generation}, socket) do
    socket =
      assign(socket, :body, socket.assigns.match && Systems.view_body(socket.assigns.match))

    query =
      if is_integer(socket.assigns[:wanted]),
        do:
          [at: History.iso(socket.assigns.wanted)] ++
            SessionInterval.query(socket.assigns.interval),
        else: []

    {:noreply,
     push_navigate(socket,
       to: ~p"/browse/node/#{socket.assigns.uuid}/systems/#{socket.assigns.local_name}?#{query}",
       replace: true
     )}
  end

  # the node connected or disconnected: the link to the live view follows
  def handle_info({:state_change, topic, state}, %{assigns: %{live_address: topic}} = socket)
      when is_binary(topic),
      do: {:noreply, assign(socket, :live, Map.get(state, :state) == :initialized)}

  def handle_info(_message, socket), do: {:noreply, socket}

  # The address of the session's node, and whether a client of it is
  # connected and initialised now; a client busy in its handshake counts as
  # not connected rather than holding up the page.
  defp load_live(%{assigns: %{node: %{host: host, port: port}}} = socket)
       when is_binary(host) and is_integer(port) do
    node_id = {String.to_charlist(host), port}

    live =
      match?({:ok, %{state: :initialized}}, SecantService.NodeControl.client_state(node_id, 200))

    socket
    |> assign(:live_address, SecantService.Topics.node_address(node_id))
    |> assign(:live, live)
  end

  defp load_live(socket), do: socket

  defp patch_at(socket) do
    %{uuid: uuid, local_name: local_name, wanted: wanted, interval: interval} = socket.assigns
    query = [at: History.iso(wanted)] ++ SessionInterval.query(interval)

    push_patch(socket,
      to: ~p"/browse/node/#{uuid}/systems/#{local_name}?#{query}",
      replace: true
    )
  end

  # playback carried the time past the interval: the interval moves to start
  # there, keeping its width, inside the session
  defp follow(%{assigns: %{interval: {from, to}, range: range}} = socket, t) when t > to do
    start = min(t, range.end - (to - from))
    assign(socket, :interval, {start, start + (to - from)})
  end

  defp follow(socket, _t), do: socket

  # the part of the session the detail track shows: the interval, or all of it
  defp shown_range(%{assigns: %{interval: interval, range: range}}) do
    {start, stop} = SessionInterval.bounds(interval, range)
    %{start: start, end: stop}
  end

  defp schedule_tick(token), do: Process.send_after(self(), {:tick, token}, tick_ms())

  # `known`: `{ms, readings}`, the state last read, which the next starts from
  defp reader(known) do
    known = with {t, readings} <- known, do: {History.end_of_ms(t), readings}

    Application.get_env(:secant_service, :system_view_history_reader, fn ids, at ->
      SecNodes.latest_readings(ids, at: at, known: known)
    end)
  end

  defp clock,
    do:
      Application.get_env(:secant_service, :system_view_clock, fn ->
        System.monotonic_time(:millisecond)
      end)

  defp tick_ms, do: Application.get_env(:secant_service, :system_view_tick_ms, 250)

  ## Rendering

  attr :body, :any, required: true
  attr :sys, :map, required: true

  defp view_body(assigns) do
    ~H"""
    {@body.(SystemView.body_assigns(assigns))}
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:browse}>
      <:actions>
        <.link
          navigate={~p"/browse/node/#{@uuid}?#{SessionInterval.query(@interval)}"}
          class="btn btn-sm border-line bg-transparent font-normal"
          id="back-to-session"
        >
          <.icon name="hero-arrow-left-micro" class="size-4" /> Recording
        </.link>
      </:actions>

      <%= if @status == :ok and @body do %>
        <div class="flex flex-col gap-4" id="system-history">
          <%!-- the header and the timeline, kept in view below the top bar
                however far the body scrolls --%>
          <div
            id="history-controls"
            class="sticky top-[var(--app-bar-h,0px)] z-20 -mt-4 flex flex-col gap-4 bg-base-200 pt-4"
          >
            <header class="flex flex-wrap items-center gap-x-3 gap-y-1 rounded-box border border-line bg-base-100 px-4 py-3">
              <h1 class="text-lg font-bold tracking-tight">{@match.local_name}</h1>
              <span class="rounded bg-base-300 px-1.5 py-0.5 font-mono text-[11px]">
                {@match.system}:{@match.version}
              </span>
              <span :if={@match.description} class="text-sm text-muted">{@match.description}</span>
              <span class="flex-1"></span>
              <span class="font-mono text-xs text-muted">{@node.equipment_id} · recording</span>
              <.link
                :if={@live}
                id="open-live"
                navigate={~p"/systems/#{@live_address}/#{@match.local_name}"}
                class="btn btn-xs btn-ghost"
              >
                <.icon name="hero-signal-micro" class="size-4" /> Live
              </.link>
            </header>

            <section class="flex flex-col gap-3 rounded-box border border-line bg-base-100 p-4">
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
                range={@range}
                interval={@interval}
                at={@shown}
              />
              <.timeline
                id="history-timeline"
                range={SessionInterval.clip(@range, @interval)}
                at={@shown}
                in_gap={History.in_gap?(@range.gaps, @shown)}
              />
            </section>
          </div>

          <section class="rounded-box border border-line bg-base-100 p-4" id="history-body">
            <.view_body body={@body} sys={@sys} />
          </section>
        </div>
      <% else %>
        <div
          id="system-unavailable"
          class="mx-auto mt-16 max-w-xl rounded-box border border-line bg-base-100 p-6 text-center"
        >
          <p class="font-semibold">{unavailable_title(@status, @local_name)}</p>
          <p class="mt-1 text-sm text-muted">{unavailable_text(@status)}</p>
          <.link navigate={~p"/browse/node/#{@uuid}"} class="btn btn-sm btn-ghost mt-3">
            Back to the recording
          </.link>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  defp spans_reader do
    Application.get_env(:secant_service, :system_view_spans_reader, &SecNodes.spans_of_session/1)
  end

  defp unavailable_title(:nothing_recorded, _name), do: "Nothing was recorded"
  defp unavailable_title(:not_found, _name), do: "Recording not found"
  defp unavailable_title(:unreadable, _name), do: "The recording could not be read"
  defp unavailable_title(_status, name), do: "No view for #{name}"

  defp unavailable_text(:nothing_recorded),
    do: "This recording has no recorded time and no readings of the view's parameters."

  defp unavailable_text(:not_found), do: "It may have been deleted from the trash."
  defp unavailable_text(:unreadable), do: "The database did not answer; try again shortly."

  defp unavailable_text(_status),
    do: "The recording does not declare this system, or no system definition gives it a view."
end
