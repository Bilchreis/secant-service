defmodule SecantServiceWeb.NodeBrowserLive.Index do
  @moduledoc """
  Historical view of one recorded SEC node: the same header and module rail
  as the live dashboard, with the selected module's history as the main
  panel (no live values, no controls).

  A session with recording spans gets a session bar
  (`SecantServiceWeb.SessionInterval.Bar`): its interval is what the plot
  shows, kept in the address (`from`, `to`) across modules and on the links
  to the session's system views. The bar and the plot follow each other in
  the browser; the page hears of the interval when a gesture ends.
  """
  use SecantServiceWeb, :live_view

  alias SecantService.PlotDB.Gaps
  alias SecantService.SecNodes
  alias SecantServiceWeb.DashboardComponents
  alias SecantServiceWeb.SessionInterval
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.SystemView.History

  import SecantServiceWeb.DashboardComponents.NodeHeader
  import SecantServiceWeb.DashboardComponents.ModuleRail
  import SecantServiceWeb.DashboardComponents.ModuleDetail
  import SecantServiceWeb.NodeBrowserLive.AcquisitionCycles
  import SecantServiceWeb.SessionInterval.Bar

  @impl true
  def mount(params, _session, socket) do
    node =
      case SecNodes.get_sec_node(params["uuid"]) do
        {:ok, node} -> node
        {:error, _reason} -> nil
      end

    socket =
      socket
      |> assign(:node, node)
      # before the matches are worked out, so a load in between is not missed
      |> assign(:systems_generation, follow_system_definitions(socket))
      |> follow_secop_check(node)
      |> assign(:systems, systems_for(node))
      |> follow_schemata(node)
      |> assign(:selected_module, nil)
      |> assign(:plot_param, nil)
      |> assign(:session_range, session_range(node))
      |> assign(:distributed, distributed(node))
      |> assign(:interval, nil)
      |> assign(:page_title, if(node, do: node.equipment_id, else: "Recording not found"))
      |> stream_configure(:cycles, dom_id: &"cycle-#{&1.id}")
      |> follow_cycles(node)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, %{assigns: %{node: nil}} = socket) do
    _ = params
    {:noreply, socket}
  end

  def handle_params(params, _uri, socket) do
    modules = socket.assigns.node.modules

    selected =
      case Enum.find(modules, &(&1.name == params["module"])) do
        nil -> default_module(modules)
        module -> module.name
      end

    socket =
      if selected == socket.assigns.selected_module do
        socket
      else
        socket |> assign(:selected_module, selected) |> assign(:plot_param, nil)
      end

    {:noreply, follow_interval(socket, interval_of(params, socket.assigns.session_range))}
  end

  defp interval_of(_params, :none), do: nil
  defp interval_of(params, range), do: SessionInterval.parse(params, range)

  # an interval the page did not hear from the bar (browser back or forward,
  # an acquisition picked) is sent to it, and from it to the plot
  defp follow_interval(%{assigns: %{interval: interval}} = socket, interval), do: socket

  defp follow_interval(socket, interval) do
    {from, to} =
      if interval, do: interval, else: {nil, nil}

    socket
    |> assign(:interval, interval)
    |> push_event("session-interval", %{from: from, to: to})
  end

  @impl true
  def handle_event("select_module", %{"module" => module}, socket) do
    # the next plot spans the session as it is now (a recording one grew)
    socket = refresh_session_range(socket)
    {:noreply, push_patch(socket, to: page_path(socket, module))}
  end

  # the bar's interval once a gesture ended, or the plot's after a zoom
  def handle_event("interval_end", %{"from" => from, "to" => to}, socket)
      when is_integer(from) and is_integer(to) do
    case socket.assigns.session_range do
      :none ->
        {:noreply, socket}

      range ->
        socket = assign(socket, :interval, SessionInterval.clamp({from, to}, range))
        {:noreply, push_patch(socket, to: page_path(socket), replace: true)}
    end
  end

  def handle_event("interval_end", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("plot_parameter", %{"param" => param}, socket) do
    plot_param = if param in ["", socket.assigns.plot_param], do: nil, else: param
    {:noreply, assign(socket, :plot_param, plot_param)}
  end

  # a cycle's time as the interval: from its start to its end, or to the
  # session's end while it runs
  # (the session as it is now: a cycle can have started after the page opened)
  def handle_event("cycle_interval", params, socket) do
    socket = refresh_session_range(socket)

    with range when range != :none <- socket.assigns.session_range,
         from when is_integer(from) <- parse_ms(params["from"]) do
      to = parse_ms(params["to"]) || range.end
      interval = SessionInterval.clamp({from, to}, range)

      {:noreply,
       socket
       |> follow_interval(interval)
       |> then(&push_patch(&1, to: page_path(&1), replace: true))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("more_cycles", _params, %{assigns: %{cycles_after: after_key}} = socket)
      when is_binary(after_key) do
    {:noreply, load_cycles(socket, socket.assigns.node, after: after_key)}
  end

  def handle_event("more_cycles", _params, socket), do: {:noreply, socket}

  # A cycle of this session started, ended or got its data
  @impl true
  def handle_info({:acquisition_cycle, uuid, id}, %{assigns: %{node: %{uuid: uuid}}} = socket) do
    case SecNodes.get_acquisition_cycle(id, load: [:channel_roles]) do
      {:ok, cycle} ->
        {:noreply, insert_cycle(socket, cycle)}

      {:error, _reason} ->
        {:noreply, socket}
    end
  end

  def handle_info({:acquisition_cycle, _uuid, _id}, socket), do: {:noreply, socket}

  # This session's services stopped or started: when that changed its state,
  # its cycles are shown again from the first page.
  def handle_info(
        {:node_services_stopped, node_id},
        %{assigns: %{node: %{node_id: node_id}}} = socket
      ),
      do: {:noreply, refresh_session_state(socket)}

  # (a node reconnecting with a new uuid archives this session: it is ready
  # under the new one)
  def handle_info(
        {:node_services_ready, node_id, _uuid},
        %{assigns: %{node: %{node_id: node_id}}} = socket
      ),
      do: {:noreply, refresh_session_state(socket)}

  # its services stopped before
  def handle_info({:node_closed, _node_id}, socket), do: {:noreply, socket}
  def handle_info({:node_services_stopped, _node_id}, socket), do: {:noreply, socket}
  def handle_info({:node_services_ready, _node_id, _uuid}, socket), do: {:noreply, socket}

  # The SECoP check of a node stored moments ago is done
  def handle_info({:secop_check, uuid, check_result}, %{assigns: %{node: %{uuid: uuid}}} = socket) do
    {:noreply, assign(socket, :node, %{socket.assigns.node | check_result: check_result})}
  end

  def handle_info({:secop_check, _uuid, _check_result}, socket), do: {:noreply, socket}

  # Where the node's systems are defined, resolved in the background
  def handle_info({:schemata, uuid, schemata}, %{assigns: %{node: %{uuid: uuid}}} = socket) do
    node = %{socket.assigns.node | schemata: schemata}

    {:noreply,
     socket |> assign(:node, node) |> assign(:schemata, SecantService.Schemata.load(schemata))}
  end

  def handle_info({:schemata, _uuid, _schemata}, socket), do: {:noreply, socket}

  # The system definitions directory was loaded again: a node with systems
  # re-mounts in place, keeping the module, to show the new definitions.
  def handle_info({:system_definitions, generation}, socket) do
    %{systems_generation: seen, systems: systems, node: node} = socket.assigns

    if is_integer(seen) and generation > seen and node != nil and systems.tree != [] do
      {:noreply, push_navigate(socket, to: page_path(socket), replace: true)}
    else
      {:noreply, socket}
    end
  end

  # A node stored moments ago may still be waiting for its SECoP check.
  # Subscribe, then read again, so a result in between is not missed.
  defp follow_secop_check(socket, %{check_result: nil} = node) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.secop_checks())

      case SecNodes.get_sec_node_background_results(node.uuid) do
        {:ok, %{check_result: result}} -> assign(socket, :node, %{node | check_result: result})
        _unreadable -> socket
      end
    else
      socket
    end
  end

  defp follow_secop_check(socket, _node), do: socket

  # Subscribe before reading the generation, so a load in between is not missed.
  defp follow_system_definitions(socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.system_definitions())
      SecantServiceWeb.Systems.generation()
    end
  end

  def selected_module(%{modules: modules}, name), do: Enum.find(modules, &(&1.name == name))

  # the systems spread over several nodes that this session was part of
  defp distributed(nil), do: []
  defp distributed(node), do: SecantService.DistributedSystems.roots_of_session(node.uuid)

  # their history at the end of what is shown, nil without a recorded time
  defp distributed_paths(_roots, :none, _interval), do: []

  defp distributed_paths(roots, range, interval) do
    {_from, to} = SessionInterval.bounds(interval, range)

    for {root, nodes} <- roots,
        do: {root, nodes, SystemNav.history_path(root, at: History.iso(to))}
  end

  # the recorded node's SECoP system bindings and matched role modules, for
  # the module panel's membership and custom module plot
  defp systems_for(nil), do: %{bindings: %{}, matches: %{}, tree: [], view_paths: %{}}

  defp systems_for(node) do
    bindings = SecantService.Systems.bindings(node)

    %{
      bindings: bindings,
      matches: SecantServiceWeb.Systems.matches(node, bindings),
      tree: SecantService.Systems.tree(node),
      view_paths:
        for(
          {local_name, _match} <- SecantServiceWeb.Systems.views(node),
          into: %{},
          do: {local_name, ~p"/browse/node/#{node.uuid}/systems/#{local_name}"}
        )
    }
  end

  # Where the node's systems are defined, as the background job stored it
  # (see the dashboard); nil until it is done. A node recorded before there
  # was this job is queued now, rather than at the scheduler's next run
  # (the job is unique per node, so this adds none while one is queued).
  defp follow_schemata(socket, nil), do: assign(socket, :schemata, nil)

  defp follow_schemata(socket, %{schemata: nil} = node) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.schemata())

      case SecNodes.get_sec_node_background_results(node.uuid) do
        {:ok, %{schemata: nil}} -> SecNodes.run_resolve_schemata(node)
        {:ok, %{schemata: stored}} -> send(self(), {:schemata, node.uuid, stored})
        _unreadable -> :ok
      end
    end

    assign(socket, :schemata, nil)
  end

  defp follow_schemata(socket, node),
    do: assign(socket, :schemata, SecantService.Schemata.load(node.schemata))

  # The session's acquisition cycles, a page at a time (no samples are read).
  # Subscribe before the first page, so a cycle changing in between is not
  # missed; a live session's first cycle shows the section.
  defp follow_cycles(socket, nil) do
    socket
    |> assign(has_cycles?: false, cycles_after: nil, cycles_oldest: nil, expected_roles: %{})
    |> stream(:cycles, [])
  end

  defp follow_cycles(socket, node) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(
        SecantService.PubSub,
        SecantService.Topics.acquisition_cycles(node.uuid)
      )

      # the session going inactive (or active again) changes how its
      # unfinished cycles read
      Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    end

    expected_roles =
      for {controller, channels} <- SecantService.Acquisition.recordable_controllers(node.modules),
          into: %{},
          do: {controller.name, Enum.map(channels, & &1.role)}

    socket
    |> assign(
      has_cycles?: false,
      cycles_after: nil,
      cycles_oldest: nil,
      expected_roles: expected_roles
    )
    |> stream(:cycles, [])
    |> load_cycles(node, [])
  end

  # The first page is read before anything is replaced: when it can't be
  # read, the page keeps what it shows, and the next broadcast tries again.
  defp refresh_session_state(%{assigns: %{node: node}} = socket) do
    with {:ok, %{state: state}} when state != node.state <-
           SecNodes.get_sec_node_state(node.uuid, not_found_error?: false),
         {:ok, page} <- read_cycles(node, []) do
      socket
      |> assign(:node, %{node | state: state})
      |> show_cycles(page, reset: true)
    else
      _unchanged_or_unreadable -> socket
    end
  end

  defp load_cycles(socket, node, page) do
    case read_cycles(node, page) do
      {:ok, cycles} -> show_cycles(socket, cycles, reset: false)
      :error -> socket
    end
  end

  defp read_cycles(node, page) do
    case SecNodes.acquisition_cycles_of_session(node.uuid, page: [limit: 50] ++ page) do
      {:ok, %{results: _, more?: _} = cycles} -> {:ok, cycles}
      {:error, _reason} -> :error
    end
  end

  # a page of cycles, after the ones shown or (`reset: true`) in their place
  defp show_cycles(socket, %{results: results, more?: more?}, reset: reset?) do
    cursor =
      case List.last(results) do
        %{__metadata__: %{keyset: keyset}} when more? -> keyset
        _ -> nil
      end

    oldest =
      case List.last(results) do
        %{started_at: started_at, id: id} -> {started_at, id}
        nil -> if reset?, do: nil, else: socket.assigns.cycles_oldest
      end

    socket
    |> assign(:has_cycles?, (socket.assigns.has_cycles? and not reset?) or results != [])
    |> assign(:cycles_after, cursor)
    |> assign(:cycles_oldest, oldest)
    |> stream(:cycles, results, reset: reset?)
  end

  # A changed cycle is shown, or updated in place, unless it comes after the
  # pages loaded so far (in their order: started_at, then id, descending):
  # its own page shows it once loaded.
  defp insert_cycle(%{assigns: %{cycles_after: after_key, cycles_oldest: oldest}} = socket, cycle)
       when is_binary(after_key) and oldest != nil do
    if after_loaded?(cycle, oldest),
      do: socket,
      else: socket |> assign(:has_cycles?, true) |> stream_insert(:cycles, cycle, at: 0)
  end

  defp insert_cycle(socket, cycle),
    do: socket |> assign(:has_cycles?, true) |> stream_insert(:cycles, cycle, at: 0)

  defp after_loaded?(%{started_at: started_at, id: id}, {oldest_at, oldest_id}) do
    case DateTime.compare(started_at, oldest_at) do
      :lt -> true
      :eq -> id < oldest_id
      :gt -> false
    end
  end

  # this page's address: the module (the selected one unless given) and the interval
  defp page_path(socket, module \\ nil) do
    %{node: node, selected_module: selected, interval: interval} = socket.assigns
    module = module || selected
    query = if(module, do: [module: module], else: []) ++ SessionInterval.query(interval)
    ~p"/browse/node/#{node.uuid}?#{query}"
  end

  # The session's timeline from its recording spans (one query), as a system
  # view has it: `:none` without spans, or when they cannot be read.
  defp parse_ms(value) when is_binary(value) do
    case Integer.parse(value) do
      {ms, ""} -> ms
      _ -> nil
    end
  end

  defp parse_ms(_value), do: nil

  # a session still recording ends later now than when the page opened
  defp refresh_session_range(%{assigns: %{session_range: :none}} = socket), do: socket

  defp refresh_session_range(socket),
    do: assign(socket, :session_range, session_range(socket.assigns.node))

  defp session_range(nil), do: :none

  defp session_range(node) do
    with {:ok, spans} <- SecNodes.spans_of_session(node.uuid),
         {{_, _}, _gaps} = covered <- Gaps.from_spans(spans, System.os_time(:millisecond)) do
      History.range(covered, nil, nil)
    else
      _ -> :none
    end
  end

  @doc "The value of the plot host's `data-session-interval`: `from,to`, empty for all, nil without a bar."
  def interval_host(:none, _interval), do: nil
  def interval_host(_range, nil), do: ""
  def interval_host(_range, {from, to}), do: "#{from},#{to}"

  @doc "The paths of the session's system views, with the interval in each."
  def view_paths(paths, interval) do
    case SessionInterval.query(interval) do
      [] ->
        paths

      query ->
        Map.new(paths, fn {name, path} -> {name, path <> "?" <> URI.encode_query(query)} end)
    end
  end

  def plot_id(node, module_name, plot_param) do
    "hplot:#{node.uuid}:#{module_name}:#{plot_param || "module"}"
  end

  # The first module in display order, preferring one with a value to plot, so
  # the page does not open on an empty chart.
  defp default_module(modules) do
    ordered =
      modules |> DashboardComponents.group_modules() |> Enum.flat_map(fn {_, ms} -> ms end)

    case Enum.find(ordered, fn m -> Enum.any?(m.parameters, &(&1.name == "value")) end) ||
           List.first(ordered) do
      nil -> nil
      module -> module.name
    end
  end
end
