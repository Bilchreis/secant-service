defmodule SecantServiceWeb.SystemRecordingsLive.Index do
  @moduledoc """
  The recordings by system: one row per system that was recorded, whether or
  not it is running now, opening to its recordings
  (`SecantServiceWeb.RecordedSystems`). The other list of the Recordings page is
  `SecantServiceWeb.DataBrowserLive.Index`.

  The open row is in the address, one at a time.

  ## Reading

  The list is read off the page process, one read at a time: when node
  services start or stop, when the distributed systems change, and every 15
  seconds, since spans and contributions are stored after the events that cause
  them. What happens during a read is collected into one more.

  Which systems have a view is matched afterwards, only for the rows and the
  recordings on screen, and kept by session until system definitions are
  loaded: a stored description does not change.

  The reader and the interval can be replaced for tests
  (`:recorded_systems_reader`, `:recorded_systems_read_ms`).
  """
  use SecantServiceWeb, :live_view

  on_mount SecantServiceWeb.SystemsLive.Forget

  require Logger

  alias SecantService.NodeGroups
  alias SecantService.Topics
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemViewComponents.SystemNav, as: Nav

  import SecantServiceWeb.RecordingsComponents
  import SecantServiceWeb.SystemView.Runs.Components, only: [duration: 1]

  @systems_shown 50
  @recordings_shown 20

  @impl true
  def mount(_params, _session, socket) do
    # before anything is read, so a change in between is not missed
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.distributed_systems())
    end

    socket =
      socket
      |> assign(:page_title, "Recordings by system")
      # nil until it was read
      |> assign(:systems, nil)
      |> assign(:contributed, %{})
      # the distributed systems that a definition gives a view, by root
      |> assign(:viewable, MapSet.new())
      |> assign(:list_failed?, false)
      |> assign(:views_failed?, false)
      |> assign(:read, :none)
      # by session, nil for one that is gone
      |> assign(:views, %{})
      # the sessions being matched
      |> assign(:matching, nil)
      |> assign(:limit, @systems_shown)
      |> assign(:recordings_limit, @recordings_shown)
      |> assign(:open, nil)
      # leads to the open row once, when the page is entered
      |> assign(:reveal?, true)
      |> assign_distributed()

    if connected?(socket) do
      :timer.send_interval(read_ms(), :read)
      {:ok, read(socket)}
    else
      {:ok, socket}
    end
  end

  defp read_ms, do: Application.get_env(:secant_service, :recorded_systems_read_ms, 15_000)

  defp reader,
    do:
      Application.get_env(
        :secant_service,
        :recorded_systems_reader,
        SecantService.RecordedSystems
      )

  @impl true
  def handle_params(params, _uri, socket) do
    open = RecordedSystems.key(params)
    socket = if open == nil, do: assign(socket, :reveal?, false), else: socket

    {:noreply,
     socket
     |> assign(open: open, recordings_limit: @recordings_shown)
     |> reach_open()
     |> match_views()}
  end

  ## Reading the list

  # `read` is :none, :running, or :again with changes since the read began
  defp read(%{assigns: %{read: :none}} = socket) do
    reader = reader()

    socket
    |> assign(:read, :running)
    |> start_async(:list, fn ->
      with {:ok, stored} <- reader.read(),
           do: {:ok, RecordedSystems.list(stored, System.os_time(:millisecond))}
    end)
  end

  defp read(socket), do: assign(socket, :read, :again)

  @impl true
  def handle_async(:list, result, %{assigns: %{read: read}} = socket) do
    socket =
      case result do
        {:ok, {:ok, %{systems: systems, contributed: contributed}}} ->
          socket
          |> assign(systems: systems, contributed: contributed, list_failed?: false)
          |> assign_viewable()
          |> reach_open()
          |> reveal()
          |> match_views()

        failed ->
          failed(socket, :list_failed?, failed)
      end

    socket = assign(socket, :read, :none)
    {:noreply, if(read == :again, do: read(socket), else: socket)}
  end

  # given up: definitions were loaded meanwhile, or none of it is shown any more
  def handle_async(:views, _result, %{assigns: %{matching: nil}} = socket),
    do: {:noreply, socket}

  def handle_async(:views, {:ok, {:ok, found}}, socket) do
    %{matching: asked, views: views} = socket.assigns
    # a session that is gone is not asked for again
    found = Map.merge(Map.new(asked, &{&1, nil}), found)
    views = views |> Map.take(shown_sessions(socket)) |> Map.merge(found)

    {:noreply,
     socket
     |> assign(views: views, matching: nil, views_failed?: false)
     |> match_views()}
  end

  # tried again with the next read of the list
  def handle_async(:views, failed, socket),
    do: {:noreply, socket |> assign(:matching, nil) |> failed(:views_failed?, failed)}

  defp failed(socket, which, reason) do
    Logger.warning("recorded systems: could not be read: #{inspect(reason)}")
    assign(socket, which, true)
  end

  # the list begins long enough to have the row of the address
  defp reach_open(%{assigns: %{systems: [_ | _] = systems, open: open, limit: limit}} = socket) do
    case Enum.find_index(systems, &(&1.key == open)) do
      nil -> socket
      index -> assign(socket, :limit, max(limit, index + 1))
    end
  end

  defp reach_open(socket), do: socket

  defp reveal(%{assigns: %{reveal?: true, open: open}} = socket) do
    socket
    |> assign(:reveal?, false)
    |> push_event("reveal-row", %{id: "recorded-" <> NodeGroups.dom_id(open)})
  end

  defp reveal(socket), do: socket

  ## Matching views

  defp match_views(%{assigns: %{systems: nil}} = socket), do: socket

  defp match_views(socket) do
    %{views: views, matching: matching} = socket.assigns
    wanted = socket |> shown_sessions() |> Enum.reject(&is_map_key(views, &1))

    cond do
      wanted == [] -> assign(socket, matching: nil, views_failed?: false)
      matching != nil and wanted -- matching == [] -> socket
      true -> start_matching(socket, wanted)
    end
  end

  # one that still runs is dropped: this one asks for all of its sessions that
  # are still shown
  defp start_matching(socket, uuids) do
    reader = reader()

    socket
    |> assign(:matching, uuids)
    |> start_async(:views, fn ->
      with {:ok, sessions} <- reader.descriptions(uuids),
           do: {:ok, Map.new(sessions, fn {uuid, s} -> {uuid, RecordedSystems.views(s)} end)}
    end)
  end

  # the sessions whose views are shown: the last of each row, and those listed
  # under the open one
  defp shown_sessions(%{assigns: assigns}) do
    for %{key: {{:node, _}, _}} = system <- Enum.take(assigns.systems, assigns.limit),
        count = if(system.key == assigns.open, do: assigns.recordings_limit, else: 1),
        recording <- Enum.take(system.recordings, count),
        uniq: true,
        do: recording.uuid
  end

  ## Events

  @impl true
  def handle_info({:system_definitions, _generation}, socket) do
    # what was matched, or is being, used the old ones
    {:noreply, socket |> assign(matching: nil, views: %{}) |> assign_viewable() |> match_views()}
  end

  def handle_info(:distributed_systems, socket),
    do: {:noreply, socket |> assign_distributed() |> read()}

  def handle_info({event, _node_id, _uuid}, socket) when event == :node_services_ready,
    do: {:noreply, read(socket)}

  def handle_info({event, _node_id}, socket)
      when event in [:node_services_stopped, :node_closed],
      do: {:noreply, read(socket)}

  # the timer need not read again what is being read
  def handle_info(:read, %{assigns: %{read: :none}} = socket), do: {:noreply, read(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("retry", _params, socket), do: {:noreply, read(socket)}

  def handle_event("more_systems", _params, socket),
    do: {:noreply, socket |> update(:limit, &(&1 + @systems_shown)) |> match_views()}

  def handle_event("more_recordings", _params, socket),
    do:
      {:noreply, socket |> update(:recordings_limit, &(&1 + @recordings_shown)) |> match_views()}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # what the nodes of the distributed systems are doing now, by root
  defp assign_distributed(socket),
    do: assign(socket, :distributed, Map.new(DistributedSystems.list(), &{&1.root, &1}))

  defp assign_viewable(socket) do
    viewable =
      for %{key: {:distributed, root}, references: references} <- socket.assigns.systems || [],
          Enum.any?(references, &Systems.view_for?/1),
          into: MapSet.new(),
          do: root

    assign(socket, :viewable, viewable)
  end

  ## Rendering

  # Whether a system can be seen: true, false, or nil when that is not known
  # (yet), or when nothing of it was recorded
  defp view?(%{recordings: []}, _viewable, _views, _contributed), do: nil

  defp view?(%{key: {:distributed, root}}, viewable, _views, _contributed),
    do: MapSet.member?(viewable, root)

  defp view?(%{recordings: [last | _]} = system, _viewable, views, contributed) do
    case target(system, last, views, contributed) do
      :unknown -> nil
      target -> target != nil
    end
  end

  # the system that a session opens, nil when none has a view
  defp target(system, %{uuid: uuid}, views, contributed) do
    case views do
      %{^uuid => %{} = matched} ->
        RecordedSystems.target(matched, system.name, RecordedSystems.roots(contributed, uuid))

      %{^uuid => nil} ->
        nil

      _ ->
        :unknown
    end
  end

  defp recording_path(%{key: {:distributed, root}}, run, _target),
    do: SystemNav.history_path(root, at: History.iso(run.stop))

  defp recording_path(_system, _session, :unknown), do: nil
  defp recording_path(_system, session, nil), do: ~p"/browse/node/#{session.uuid}"

  defp recording_path(_system, session, target),
    do: ~p"/browse/node/#{session.uuid}/systems/#{target}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:browse}>
      <div class="sc-directory flex flex-col gap-4">
        <.recordings_header by={:systems} />

        <div
          :if={@list_failed? or @views_failed?}
          id="recorded-systems-failed"
          role="alert"
          class="flex flex-wrap items-center gap-3 rounded-box border border-error bg-error/10 px-4 py-3 text-sm"
        >
          <.icon name="hero-exclamation-triangle-micro" class="size-4 shrink-0 text-error" />
          <span class="min-w-0 flex-1">
            The recorded systems could not be read: the database did not answer.
          </span>
          <button
            type="button"
            id="recorded-systems-retry"
            phx-click="retry"
            disabled={@read != :none or @matching != nil}
            class="btn btn-sm btn-outline"
          >
            Try again
          </button>
        </div>

        <div
          :if={@systems == nil and not @list_failed?}
          id="recorded-systems-loading"
          role="status"
          class="flex items-center gap-3 rounded-box border border-line bg-base-100 px-4 py-6 text-sm text-muted"
        >
          <span class="loading loading-spinner loading-sm"></span> Reading the recorded systems…
        </div>

        <div
          :if={@systems == []}
          id="recorded-systems-empty"
          class="rounded-box border border-dashed border-line px-6 py-10 text-center"
        >
          <.icon name="hero-squares-2x2" class="size-8 text-muted" />
          <p class="mt-2 font-semibold">No system was recorded</p>
          <p class="mt-1 text-sm text-muted">
            Systems are listed once a recorded node declares them. Recordings of nodes without
            systems are in the other list.
          </p>
          <.link navigate={~p"/browse"} class="btn btn-sm btn-ghost mt-3" id="recorded-to-nodes">
            Recordings by node
          </.link>
        </div>

        <div
          :if={@systems not in [nil, []]}
          class="sc-sheet rounded-box border border-line bg-base-100"
        >
          <ul id="recorded-systems" class="divide-y divide-line">
            <.system
              :for={system <- Enum.take(@systems, @limit)}
              :key={system.key}
              system={system}
              id={"recorded-" <> NodeGroups.dom_id(system.key)}
              open?={system.key == @open}
              view?={view?(system, @viewable, @views, @contributed)}
              listed={listed(system, @distributed)}
              limit={@recordings_limit}
              targets={
                if(system.key == @open, do: targets(system, @recordings_limit, @views, @contributed))
              }
            />
          </ul>
          <div :if={length(@systems) > @limit} class="border-t border-line p-2 text-center">
            <button
              type="button"
              id="more-systems"
              phx-click="more_systems"
              class="btn btn-sm btn-ghost font-normal"
            >
              Show more <span class="text-muted">({length(@systems) - @limit} further systems)</span>
            </button>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp listed(%{key: {:distributed, root}}, distributed), do: distributed[root]
  defp listed(_system, _distributed), do: nil

  # the recordings shown, each with what it opens
  defp targets(system, limit, views, contributed) do
    for recording <- Enum.take(system.recordings, limit) do
      target =
        if is_map_key(recording, :uuid), do: target(system, recording, views, contributed)

      {recording, target}
    end
  end

  attr :id, :string, required: true
  attr :system, :map, required: true, doc: "`t:RecordedSystems.system/0`"
  attr :open?, :boolean, required: true
  attr :view?, :any, required: true, doc: "nil while that is not known"
  attr :listed, :any, required: true, doc: "its entry of `DistributedSystems.list/0`, or nil"
  attr :limit, :integer, required: true
  attr :targets, :any, required: true, doc: "`{recording, target}` when it is open, or nil"

  defp system(assigns) do
    %{key: key, recordings: recordings} = assigns.system

    assigns =
      assign(assigns,
        distributed?: match?({:distributed, _}, key),
        last: List.first(recordings),
        count: length(recordings)
      )

    ~H"""
    <li
      id={@id}
      data-system={@system.name}
      data-no-view={@view? == false}
      class="scroll-mt-[calc(var(--app-bar-h,0px)+0.5rem)]"
    >
      <.link
        id={@id <> "-toggle"}
        patch={RecordedSystems.path(if(!@open?, do: @system.key))}
        aria-expanded={to_string(@open?)}
        aria-controls={@open? && @id <> "-recordings"}
        class={[
          "flex items-start gap-3 px-4 py-4 transition-colors hover:bg-base-200/60",
          "focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-primary"
        ]}
      >
        <span class={["mt-1 flex shrink-0 text-muted transition-transform", @open? && "rotate-90"]}>
          <.icon name="hero-chevron-right-micro" class="size-4" />
        </span>
        <span class="flex min-w-0 flex-1 flex-wrap items-center gap-x-3 gap-y-1">
          <span class={["min-w-0 break-all text-base font-semibold", @view? == false && "text-muted"]}>
            <span class="sc-basic">{SecantService.Util.display_name(@system.name)}</span>
            <span class="sc-advanced font-mono">{@system.name}</span>
          </span>
          <span class={[
            "sc-advanced max-w-full truncate rounded bg-base-300 px-1.5 py-px font-mono text-[11px]",
            @view? == false && "text-muted"
          ]}>
            {@system.reference}
          </span>
          <span class="inline-flex min-w-0 items-center gap-1.5 text-xs text-muted" data-nodes>
            <%= if @distributed? do %>
              <.system_icon nodes={length(@system.nodes)} />
            <% else %>
              <span class="min-w-0 break-all">{hd(@system.nodes)}</span>
            <% end %>
          </span>
          <span :if={@view? == false} class="text-xs text-muted" data-mark>no view</span>
          <span class="hidden flex-1 sm:block"></span>
          <span class="text-xs text-muted tabular-nums" data-count={@count}>
            {@count} {if(@count == 1, do: "recording", else: "recordings")}
          </span>
          <span class="text-xs sm:w-44 sm:text-right" data-last>
            <%= cond do %>
              <% @last == nil -> %>
              <% @last.recording? -> %>
                <.recording_now />
              <% true -> %>
                <.local_time
                  id={@id <> "-last"}
                  at={RecordedSystems.ended(@last)}
                  class="whitespace-nowrap text-muted tabular-nums"
                />
            <% end %>
          </span>
        </span>
      </.link>
      <div :if={@distributed?} class="px-4 pb-2.5 pl-10">
        <Nav.contributors :if={@listed} listed={@listed} />
        <p :if={!@listed} class="break-all font-mono text-[11px] text-muted" data-contributors>
          {Enum.join(@system.nodes, ", ")}
        </p>
      </div>
      <div
        :if={@open?}
        id={@id <> "-recordings"}
        class="border-t border-line bg-base-200/40 px-4 py-2 sm:pl-10"
      >
        <p :if={@count == 0} class="py-1 text-sm text-muted" data-no-recordings>
          None of its recordings is left, or they are in the trash.
        </p>
        <ul class="flex flex-col">
          <li :for={{recording, target} <- @targets} :key={recording[:uuid] || recording.start}>
            <.recording
              id={"#{@id}-#{recording[:uuid] || recording.start}"}
              recording={recording}
              path={recording_path(@system, recording, target)}
              view?={@distributed? or target != nil}
            />
          </li>
        </ul>
        <button
          :if={@count > @limit}
          type="button"
          id="more-recordings"
          phx-click="more_recordings"
          class="btn btn-sm btn-ghost font-normal"
        >
          Show more <span class="text-muted">({@count - @limit} older)</span>
        </button>
      </div>
    </li>
    """
  end

  attr :id, :string, required: true
  attr :recording, :map, required: true
  attr :path, :any, required: true, doc: "nil while it is not known what it opens"
  attr :view?, :boolean, required: true

  defp recording(assigns) do
    ~H"""
    <.link
      :if={@path}
      id={@id}
      navigate={@path}
      data-recording
      class={[recording_class(), "transition-colors hover:bg-base-300", !@view? && "text-muted"]}
    >
      <.recording_text id={@id} recording={@recording} view?={@view?} />
    </.link>
    <span :if={!@path} id={@id} data-recording class={recording_class()}>
      <.recording_text id={@id} recording={@recording} view?={@view?} />
    </span>
    """
  end

  defp recording_class,
    do: "flex flex-wrap items-center gap-x-3 gap-y-0.5 rounded px-2 py-1.5 text-sm"

  attr :id, :string, required: true
  attr :recording, :map, required: true
  attr :view?, :boolean, required: true

  defp recording_text(assigns) do
    ~H"""
    <.local_time id={@id <> "-start"} at={@recording.start} class="whitespace-nowrap tabular-nums" />
    <span class="text-xs text-muted" data-length>
      <%= cond do %>
        <% @recording.recording? -> %>
          <.recording_now />
        <% @recording.stop -> %>
          {duration(@recording.stop - @recording.start)}
        <% true -> %>
      <% end %>
    </span>
    <span :if={@recording[:nodes]} class="min-w-0 break-words font-mono text-[11px] text-muted">
      {Enum.join(@recording.nodes, ", ")}
    </span>
    <span :if={!@view?} class="text-xs" data-mark>no view</span>
    """
  end

  defp recording_now(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-1.5 whitespace-nowrap text-base-content" data-now>
      <span class="size-2 rounded-full bg-st-idle-fill"></span> recording
    </span>
    """
  end
end
