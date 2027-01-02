defmodule SecantServiceWeb.DashboardLive.Index do
  use SecantServiceWeb, :live_view

  alias SecantClient
  alias SecantClient.NodeDiscover
  alias SecantClient.NodeSupervisor
  alias SecantService.Acquisition
  alias SecantService.Model
  alias SecantService.NodeGroups
  alias SecantService.NodeManager
  alias SecantService.Recording
  alias SecantService.SecNodes.Module
  alias SecantServiceWeb.Components.AcquisitionGoal
  alias SecantServiceWeb.Components.Sparkline

  alias SecantService.Topics
  alias SecantServiceWeb.DashboardComponents
  alias SecantServiceWeb.DashboardComponents.ModuleGrid
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SECoPComponents
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.ValueFormat
  alias SecantServiceWeb.ValueFreshness
  require Logger

  alias SecantClient.NodeStatem
  import SecantServiceWeb.SECoPComponents
  import SecantServiceWeb.DashboardComponents, only: [conn_state: 1, handshake_error_text: 1]
  import SecantServiceWeb.DashboardComponents.CloseNodes
  import SecantServiceWeb.DashboardComponents.NodeTabs
  import SecantServiceWeb.DashboardComponents.NodeHeader
  import SecantServiceWeb.DashboardComponents.ModuleRail
  import SecantServiceWeb.DashboardComponents.ModuleGrid
  import SecantServiceWeb.DashboardComponents.ModuleDetail

  on_mount SecantServiceWeb.LiveTrends

  # Only the connected LiveView subscribes. The first, static render runs in
  # the process of the HTTP request, which a keep-alive connection keeps
  # around: subscribed, it would collect every batch of a busy node unread.
  defp subscribe_to_node(socket, node_id) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.processed_values(node_id))
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.plot_data(node_id))
    end
  end

  defp unsubscribe_from_node(node_id) do
    Phoenix.PubSub.unsubscribe(SecantService.PubSub, Topics.processed_values(node_id))
    Phoenix.PubSub.unsubscribe(SecantService.PubSub, Topics.plot_data(node_id))
  end

  defp sync_acquisition_subscription(socket) do
    prev_uuid = socket.assigns[:acq_cycles_uuid]
    next_uuid = socket.assigns.current_node && socket.assigns.current_node.uuid

    if prev_uuid != next_uuid do
      if connected?(socket) do
        if prev_uuid,
          do:
            Phoenix.PubSub.unsubscribe(SecantService.PubSub, Topics.acquisition_cycles(prev_uuid))

        if next_uuid,
          do: Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.acquisition_cycles(next_uuid))
      end

      assign(socket, :acq_cycles_uuid, next_uuid)
    else
      socket
    end
  end

  @impl true
  def mount(_params, _session, socket) do
    # before the model is read, so a change in between is not missed
    if connected?(socket) do
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "descriptive_data_change")
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "state_change")
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "secop_conn_state")
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "new_node")
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.secop_checks())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.schemata())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.distributed_systems())
    end

    model = Model.get_initial_model()

    if model.active_nodes == %{} do
      Logger.debug("No active nodes detected")
    end

    socket =
      socket
      # before the matches are worked out, so a load in between is not missed
      |> assign(:systems_generation, follow_system_definitions(socket))
      |> assign(:acq_cycles_uuid, nil)
      |> Model.to_socket(model)
      |> sync_acquisition_subscription()
      |> assign_systems()
      |> assign_node_layout()
      |> assign_card_snapshots(model.values)
      |> assign(:show_connect_modal, false)
      |> assign(:hidden_groups, MapSet.new())
      |> assign(:close_request, nil)
      # the node on screen was closed: `%{node:, timer:, message:}` until the
      # page switches, `message` being what the user is told then
      |> assign(:leaving, nil)
      |> assign(:selected_node_id, nil)
      |> assign(:selected_module, nil)
      |> assign(:plot_param, nil)
      |> assign(:flash_timers, %{})
      |> assign(:scanning, nil)
      |> assign(:connect_error, nil)
      |> assign(:connecting, nil)
      |> assign(:connect_ref, nil)
      |> assign(:connect_input, %{})
      |> assign(:page_title, "Dashboard")

    {:ok, socket}
  end

  # Subscribe before reading the generation, so a load in between is not missed.
  defp follow_system_definitions(socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
      SecantServiceWeb.Systems.generation()
    end
  end

  # (Re)load description and values of `node_id` from its running services and
  # point the value subscriptions at it.
  defp load_node(socket, node_id) do
    if current = socket.assigns.current_node, do: unsubscribe_from_node(current.node_id)

    # Subscribe before taking the snapshot so no update falls in between.
    subscribe_to_node(socket, node_id)

    model =
      socket
      |> Model.from_socket()
      |> Model.set_current_node(node_id)

    if model.current_node == nil or model.current_node.node_id != node_id do
      unsubscribe_from_node(node_id)
      if model.current_node, do: subscribe_to_node(socket, model.current_node.node_id)
    end

    socket
    |> Model.to_socket(model)
    |> sync_acquisition_subscription()
    |> assign_systems()
    |> assign_node_layout()
    |> assign_card_snapshots(model.values)
    |> assign_selected_module(socket.assigns.selected_module)
    |> drop_stale_plot_param()
  end

  # Precomputed per-node layout and routing sets, refreshed only when the
  # description or matched system cards change.
  defp assign_node_layout(socket) do
    node = socket.assigns.current_node
    uuid = node && node.uuid
    matches = socket.assigns.systems.matches

    case socket.assigns[:node_layout] do
      %{uuid: ^uuid, matches: ^matches} ->
        socket

      _ ->
        assign(socket, :node_layout, build_node_layout(node, matches))
    end
  end

  defp build_node_layout(nil, matches) do
    %{
      uuid: nil,
      matches: matches,
      rail_groups: [],
      rail_acquisition: MapSet.new(),
      card_groups: [],
      card_meta: %{},
      acq_meta: %{},
      headed: false,
      has_multiple_groups: false,
      custom_card_modules: MapSet.new(),
      acq_goal_modules: MapSet.new(),
      target_card_modules: MapSet.new(),
      sparkline_series: %{}
    }
  end

  defp build_node_layout(node, matches) do
    modules = node.modules || []

    rail_acquisition =
      for module <- modules,
          Acquisition.controller?(module),
          into: Acquisition.channel_names(modules),
          do: module.name

    rail_groups =
      for {label, mods} <- DashboardComponents.group_modules(modules) do
        entries =
          for module <- mods do
            %{
              module: module,
              has_status: Module.has_status?(module),
              search_label:
                "#{label} #{module.name}" |> String.replace("_", " ") |> String.downcase()
            }
          end

        {label, entries}
      end

    card_groups = DashboardComponents.group_cards(modules)

    custom_card_modules =
      for {name, match} <- matches,
          SecantServiceWeb.Systems.card(match) != nil,
          into: MapSet.new(),
          do: name

    card_meta =
      for {_label, _controllers, mods} <- card_groups,
          module <- mods,
          not MapSet.member?(custom_card_modules, module.name),
          into: %{} do
        {module.name, ModuleGrid.module_card_meta(node, module)}
      end

    acq_meta =
      for {_label, controllers, _mods} <- card_groups,
          controller <- controllers,
          into: %{} do
        {controller.name, ModuleGrid.acquisition_card_meta(node, controller)}
      end

    target_card_modules =
      for {name, %{target_param: param}} <- card_meta,
          param != nil,
          into: MapSet.new(),
          do: name

    acq_channel_names = Acquisition.channel_names(modules)

    acq_goal_modules =
      for module <- modules,
          MapSet.member?(acq_channel_names, module.name),
          Module.get_parameter(module, "goal") != nil,
          into: MapSet.new(),
          do: module.name

    sparkline_series = build_sparkline_series(modules, acq_channel_names)

    %{
      uuid: node.uuid,
      matches: matches,
      rail_groups: rail_groups,
      rail_acquisition: rail_acquisition,
      card_groups: card_groups,
      card_meta: card_meta,
      acq_meta: acq_meta,
      headed: length(card_groups) > 1,
      has_multiple_groups: match?([_, _ | _], card_groups),
      custom_card_modules: custom_card_modules,
      acq_goal_modules: acq_goal_modules,
      target_card_modules: target_card_modules,
      sparkline_series: sparkline_series
    }
  end

  defp build_sparkline_series(modules, acq_channel_names) do
    for module <- modules,
        value_param = Module.get_parameter(module, "value"),
        value_param != nil and ValueFormat.numeric?(value_param.datainfo),
        into: %{} do
      {module.name, sparkline_series_for(module, acq_channel_names)}
    end
  end

  defp sparkline_series_for(module, acq_channel_names) do
    if MapSet.member?(acq_channel_names, module.name) do
      ["value"]
    else
      target = DashboardComponents.plotted_target(module)

      if target != nil and ValueFormat.numeric?(Map.get(target, :datainfo)),
        do: ["value", "target"],
        else: ["value"]
    end
  end

  defp assign_card_snapshots(socket, nil) do
    assign(socket,
      status_map: %{},
      card_statuses: %{},
      card_values: %{},
      card_pollintervals: %{}
    )
  end

  defp assign_card_snapshots(socket, values) do
    {status_map, card_statuses, card_values, card_pollintervals} =
      Enum.reduce(values, {%{}, %{}, %{}, %{}}, fn {module, params}, {sm, cs, cv, cp} ->
        status = Map.get(params, "status")
        value = Map.get(params, "value")
        poll = Map.get(params, "pollinterval")

        sm = Map.put(sm, module, status_level(status))
        cs = if status != nil, do: Map.put(cs, module, status), else: cs
        cv = if value != nil, do: Map.put(cv, module, value), else: cv

        cp =
          case ValueFreshness.pollinterval_ms(poll) do
            nil -> cp
            ms -> Map.put(cp, module, ms)
          end

        {sm, cs, cv, cp}
      end)

    assign(socket,
      status_map: status_map,
      card_statuses: card_statuses,
      card_values: card_values,
      card_pollintervals: card_pollintervals
    )
  end

  # The node's SECoP system bindings and their matched role modules, worked
  # out once per description (keyed by the session uuid) rather than on every
  # render: `%{uuid:, bindings:, matches:, shown:}`, `shown` being the card
  # parameters that need live updates.
  defp assign_systems(socket) do
    node = socket.assigns.current_node
    uuid = node && node.uuid

    case socket.assigns[:systems] do
      %{uuid: ^uuid} -> socket
      _ -> socket |> assign(:systems, systems_for(node)) |> assign_schemata(node)
    end
  end

  # Where the node's systems are defined, as the background job stored it
  # (`SecantService.SecNodes.Changes.ResolveSchemata`), so the header and the
  # module panel can link each system to its schema; nil until it is done
  # (see the `:schemata` broadcast). The page fetches nothing itself.
  defp assign_schemata(socket, nil), do: assign(socket, :schemata, nil)

  defp assign_schemata(socket, node),
    do: assign(socket, :schemata, SecantService.Schemata.load(node.schemata))

  defp systems_for(nil),
    do: %{
      uuid: nil,
      bindings: %{},
      matches: %{},
      shown: MapSet.new(),
      tree: [],
      view_paths: %{},
      view_nodes: %{},
      distributed: []
    }

  defp systems_for(node) do
    bindings = SecantService.Systems.bindings(node)
    matches = SecantServiceWeb.Systems.matches(node, bindings)

    %{
      uuid: node.uuid,
      bindings: bindings,
      matches: matches,
      shown: SecantServiceWeb.Systems.shown_parameters(matches),
      tree: SecantService.Systems.tree(node)
    }
    |> put_view_links(node)
  end

  # Where the systems of the node have a view: at the node, or for one that is
  # only a part of a distributed system, in that. `distributed` are the
  # assembled systems the node contributes to, with nil for one without a view.
  # `view_nodes` has the number of nodes for the paths that lead to one.
  defp put_view_links(systems, node) do
    address = "#{node.host}:#{node.port}"
    list = DistributedSystems.list()
    assembled = DistributedSystems.assembled(list, address, node)

    own =
      for {local_name, _match} <- SecantServiceWeb.Systems.views(node),
          not is_map_key(assembled, local_name),
          into: %{},
          do: {local_name, SystemNav.view_path(address, local_name)}

    listed = Enum.filter(list, &({address, &1.root} in DistributedSystems.hidden([&1])))

    viewable =
      for %{rows: rows} <- listed, %{view?: true, local_name: path} <- rows, into: MapSet.new() do
        path
      end

    moved =
      for {local_name, path} <- assembled,
          path in viewable,
          into: %{},
          do: {local_name, SystemNav.view_path(DistributedSystems.address(), path)}

    sizes = Map.new(listed, &{&1.root, DistributedSystems.size(&1)})

    systems
    |> Map.put(:view_paths, Map.merge(own, moved))
    |> Map.put(
      :view_nodes,
      Map.new(moved, fn {name, _} -> {name, sizes[DistributedSystems.root(assembled[name])]} end)
    )
    |> Map.put(
      :distributed,
      for(
        %{root: root, entry: entry} <- listed,
        do: %{
          root: root,
          nodes: sizes[root],
          path: entry && SystemNav.view_path(entry.address, entry.target)
        }
      )
    )
  end

  # The plotted parameter may be gone after a description change.
  defp drop_stale_plot_param(%{assigns: %{plot_param: nil}} = socket), do: socket

  defp drop_stale_plot_param(socket) do
    %{current_node: node, selected_module: selected, plot_param: plot_param} = socket.assigns

    exists? =
      case selected_module(node, selected) do
        nil -> false
        module -> Enum.any?(module.parameters, &(&1.name == plot_param))
      end

    if exists?, do: socket, else: assign(socket, :plot_param, nil)
  end

  defp parse_node_param(node_param), do: Topics.parse_node_address(node_param)

  @impl true
  def handle_params(params, _uri, socket) do
    model = Model.from_socket(socket)

    requested =
      with node_param when is_binary(node_param) <- params["node"],
           {:ok, node_id} when is_map_key(model.active_nodes, node_id) <-
             parse_node_param(node_param) do
        node_id
      else
        _ -> Model.get_default_node_id(model)
      end

    current_id = model.current_node && model.current_node.node_id

    socket =
      if requested != nil and requested != current_id do
        if current_id, do: unsubscribe_from_node(current_id)

        # Subscribe before taking the snapshot so no batch falls in between.
        subscribe_to_node(socket, requested)

        # a node without running services has nothing to show: no current node
        model = Model.set_current_node(%{model | current_node: nil, values: nil}, requested)

        if model.current_node == nil, do: unsubscribe_from_node(requested)

        # the selection belongs to the previous node
        socket
        |> Model.to_socket(model)
        |> sync_acquisition_subscription()
        |> assign_systems()
        |> assign_node_layout()
        |> assign_card_snapshots(model.values)
        |> assign(selected_module: nil, plot_param: nil)
      else
        socket
      end

    socket = assign(socket, :selected_node_id, requested)

    {:noreply, assign_selected_module(socket, params["module"])}
  end

  # A node whose services are still starting: keep the requested module, so
  # `load_node/2` opens it once they are up.
  defp assign_selected_module(%{assigns: %{current_node: nil}} = socket, name),
    do: assign(socket, selected_module: name, plot_param: nil)

  defp assign_selected_module(socket, name) do
    modules = socket.assigns.current_node.modules

    selected =
      case Enum.find(modules, &(&1.name == name)) do
        nil ->
          case socket.assigns.node_layout.rail_groups do
            [{_label, [%{module: first} | _]} | _] -> first.name
            _ -> nil
          end

        module ->
          module.name
      end

    if selected == socket.assigns.selected_module do
      socket
    else
      socket
      |> assign(:selected_module, selected)
      |> assign(:plot_param, nil)
    end
  end

  # A status the node cannot read is an error, whatever it was before: the
  # last reading stays beside the error.
  defp status_level(%{error_report: [_ | _]}), do: :error
  defp status_level(%{stat_color: color}), do: color
  defp status_level(_status), do: nil

  @status_order [
    error: "error",
    warning: "warning",
    busy: "busy",
    idle: "idle",
    disabled: "disabled"
  ]

  @doc "Summary line for the node header, e.g. 12 idle · 1 busy."
  def status_counts(status_map) do
    freq = status_map |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.frequencies()

    for {key, label} <- @status_order, n = Map.get(freq, key), n do
      {"#{n} #{label}", SECoPComponents.status_to_color(key)}
    end
  end

  def selected_module(%{modules: modules}, name), do: Enum.find(modules, &(&1.name == name))
  def selected_module(_, _), do: nil

  # Includes the uuid so a description change gives the history plot a fresh
  # component instead of one initialised for the old parameter records.
  def plot_id(node, module_name, plot_param) do
    "plot:#{node.uuid}:#{node.host}:#{node.port}:#{module_name}:#{plot_param || "module"}"
  end

  ### New Values Map Update

  @impl true
  def handle_info({:description_change, pubsub_topic, state}, socket) do
    Logger.debug("node description change: #{pubsub_topic}")

    # Only the node list is updated here. The NodeManager restarts the node
    # services from the new description and then broadcasts
    # :node_services_ready, which is where the page reloads the node.
    node_id = pubsubtopic_to_node_id(pubsub_topic)
    active_nodes = Map.put(socket.assigns.active_nodes, node_id, Model.node_summary(state))

    {:noreply, assign(socket, active_nodes: active_nodes)}
  end

  def handle_info({:node_services_ready, node_id, uuid}, socket) do
    current_node = socket.assigns.current_node

    cond do
      # another node is selected and still waiting for its own services
      current_node == nil and socket.assigns.selected_node_id not in [nil, node_id] ->
        {:noreply, socket}

      current_node == nil ->
        Logger.debug("Services for #{inspect(node_id)} ready (#{uuid}), showing node")
        {:noreply, socket |> load_node(node_id) |> assign(:selected_node_id, node_id)}

      current_node.node_id == node_id and current_node.uuid != uuid ->
        Logger.debug("Services for #{inspect(node_id)} restarted (#{uuid}), reloading node")
        {:noreply, load_node(socket, node_id)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_info({:secop_check, uuid, check_result}, socket) do
    case socket.assigns.current_node do
      %{uuid: ^uuid} = node ->
        {:noreply, assign(socket, :current_node, %{node | check_result: check_result})}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_info({:schemata, uuid, schemata}, socket) do
    case socket.assigns.current_node do
      %{uuid: ^uuid} = node ->
        node = %{node | schemata: schemata}
        {:noreply, socket |> assign(:current_node, node) |> assign_schemata(node)}

      _other ->
        {:noreply, socket}
    end
  end

  # only the links: the node's description is the same
  def handle_info(:distributed_systems, %{assigns: %{current_node: %{} = node}} = socket),
    do: {:noreply, assign(socket, :systems, put_view_links(socket.assigns.systems, node))}

  # no node on screen, or its services are still starting
  def handle_info(:distributed_systems, socket), do: {:noreply, socket}

  def handle_info({:node_services_stopped, _node_id}, socket) do
    # They may be about to start again (see :node_closed for a node that is
    # gone). The node list shows the connection state; keep the last known data.
    {:noreply, socket}
  end

  # The client no longer has the node, whoever closed it.
  def handle_info({:node_closed, node_id}, socket), do: {:noreply, drop_node(socket, node_id)}

  def handle_info(:leave_closed, socket), do: {:noreply, leave_closed(socket)}

  # What became of the nodes this page asked to close
  def handle_info({:nodes_closed, result}, socket) do
    message = result_message(result)
    leaving = socket.assigns.leaving && %{socket.assigns.leaving | message: message}

    {:noreply,
     socket
     |> assign(:leaving, leaving)
     |> drop_close_request(result.closed ++ result.kept)
     |> put_timed_flash(:info, message)}
  end

  def handle_info({:conn_state, pubsub_topic, active}, socket) do
    Logger.debug("Connection state change for '#{pubsub_topic}',to: Active == #{active}")

    active_nodes = socket.assigns.active_nodes

    new_active_nodes =
      case Map.fetch(active_nodes, pubsubtopic_to_node_id(pubsub_topic)) do
        {:ok, node} -> Map.put(active_nodes, node.node_id, Map.put(node, :active, active))
        :error -> active_nodes
      end

    socket =
      socket
      |> assign(
        :active_nodes,
        new_active_nodes
      )

    {:noreply, socket}
  end

  def handle_info({:state_change, pubsub_topic, state}, socket) do
    Logger.debug("node state change: #{pubsub_topic} #{state.state}")

    node_id = pubsubtopic_to_node_id(pubsub_topic)
    active_nodes = socket.assigns.active_nodes |> Map.put(node_id, Model.node_summary(state))

    {:noreply, assign(socket, active_nodes: active_nodes)}
  end

  # This tab's manual connection reports its failure through fail_connect/2
  # (next to the form, or a flash when none is on screen); failures of other
  # nodes, e.g. discovered ones, as a flash.
  def handle_info({:new_node, pubsub_topic, :connection_failed}, socket) do
    Logger.debug("connection to: #{pubsub_topic} could not be established")

    # The client has given it up. It is listed if it was connected once, and its
    # process was started again before it said what it is
    node_id = pubsubtopic_to_node_id(pubsub_topic)

    socket =
      if is_map_key(socket.assigns.active_nodes, node_id),
        do: drop_node(socket, node_id),
        else: socket

    if socket.assigns.connecting == pubsub_topic do
      {:noreply,
       fail_connect(
         socket,
         "Could not connect to #{pubsub_topic}. Check host, port and that the node is running."
       )}
    else
      message = "Connection to node '#{pubsub_topic}' failed."

      # it must not take the place of an error that stays
      if lasting_error(socket),
        do: {:noreply, socket},
        else: {:noreply, put_timed_flash(socket, :error, message)}
    end
  end

  def handle_info({:new_node, pubsub_topic, state}, socket) do
    Logger.debug("new node discovered: #{pubsub_topic} #{inspect(state)}")

    active_nodes =
      socket.assigns.active_nodes
      |> Map.put(pubsubtopic_to_node_id(pubsub_topic), Model.node_summary(state))

    # the node this tab is connecting to closes its form and opens in the
    # dashboard; any other is news
    socket =
      if socket.assigns.connecting == pubsub_topic do
        socket
        |> assign(show_connect_modal: false, connecting: nil, connect_ref: nil)
        |> patch(~p"/dashboard?node=#{pubsub_topic}")
      else
        put_timed_flash(socket, :info, "New node '#{pubsub_topic}' discovered.")
      end

    {:noreply, assign(socket, active_nodes: active_nodes)}
  end

  @impl true
  def handle_info({:show_parameter_graph, parameter}, socket) do
    plot_param =
      if socket.assigns.plot_param == parameter.name, do: nil, else: parameter.name

    {:noreply, assign(socket, :plot_param, plot_param)}
  end

  # CommandDisplay reports how a command ended (done, error, not sent). An
  # error stays until it is closed: whoever sent it may be looking elsewhere,
  # also at another node with a module of the same name, or even of the same
  # equipment: so with the address too.
  @impl true
  def handle_info({:command_failed, node_id, message}, socket) do
    address = Topics.node_address(node_id)

    origin =
      case socket.assigns.active_nodes[node_id] do
        %{equipment_id: id} = node when id not in [nil, ""] ->
          "#{NodeGroups.display_name(node)} (#{address})"

        _unnamed ->
          address
      end

    {:noreply, put_lasting_error(socket, "#{origin}, #{message}")}
  end

  def handle_info({:put_flash, [type, message]}, socket) do
    {:noreply, put_timed_flash(socket, type, message)}
  end

  # A scan only sends a broadcast; nodes that answer arrive as :new_node and
  # are announced there. Say so when none did.
  def handle_info({:scan_done, known}, socket) do
    socket = assign(socket, :scanning, nil)

    if socket.assigns.active_nodes |> Map.keys() |> Enum.all?(&MapSet.member?(known, &1)) do
      {:noreply, put_timed_flash(socket, :info, "No new nodes answered on the local network.")}
    else
      {:noreply, socket}
    end
  end

  # secant_client reports a manual connection either way; should it not (a
  # crash before it can), the form must not stay disabled.
  # Each attempt carries its own ref, so the timer of an earlier attempt to the
  # same address cannot end a later one.
  def handle_info({:connect_timeout, ref}, %{assigns: %{connect_ref: ref}} = socket)
      when is_reference(ref) do
    {:noreply,
     fail_connect(
       socket,
       "No answer from #{socket.assigns.connecting} in time. Check host, port and that the node is running."
     )}
  end

  def handle_info({:connect_timeout, _ref}, socket), do: {:noreply, socket}

  def handle_info({:clear_flash, type, ref}, socket) do
    if socket.assigns.flash_timers[type] == ref,
      do: {:noreply, socket |> update(:flash_timers, &Map.delete(&1, type)) |> clear_flash(type)},
      else: {:noreply, socket}
  end

  # The system definitions directory was loaded again: a node with systems
  # re-mounts in place, keeping node and module, to show the new definitions.
  def handle_info({:system_definitions, generation}, socket) do
    %{systems_generation: seen, systems: systems, current_node: node} = socket.assigns

    if is_integer(seen) and generation > seen and node != nil and systems.tree != [] do
      query =
        Enum.reject(
          [node: Topics.node_address(node.node_id), module: socket.assigns.selected_module],
          &is_nil(elem(&1, 1))
        )

      {:noreply, push_navigate(socket, to: ~p"/dashboard?#{query}", replace: true)}
    else
      {:noreply, socket}
    end
  end

  # a Set or command finished; release its lock even if the widget that
  # sent it is no longer on screen
  def handle_info({:in_flight_done, key}, socket) do
    SecantServiceWeb.InFlight.release(key)
    {:noreply, socket}
  end

  # NodeValues publishes the changed values of a node in one batch per
  # interval (250 ms by default), the current value per parameter, so each viewer handles
  # a few messages per second however fast the node updates.
  @impl true
  def handle_info({:value_updates, node_id, batch}, socket) do
    values = socket.assigns.values

    socket =
      case socket.assigns.current_node do
        # a batch of the previous node can still be queued after a switch
        %{node_id: ^node_id, host: host, port: port} when is_map(values) ->
          node_id_str = "#{host}:#{port}"
          selected = socket.assigns.selected_module
          shown = socket.assigns.systems.shown
          node = socket.assigns.current_node
          layout = socket.assigns.node_layout

          acc0 = %{
            status_map: socket.assigns.status_map,
            card_statuses: socket.assigns.card_statuses,
            card_values: socket.assigns.card_values,
            card_pollintervals: socket.assigns.card_pollintervals,
            status_changed?: false,
            values_changed?: false,
            polls_changed?: false
          }

          acc =
            Enum.reduce(batch, acc0, fn {{module, accessible}, data_report}, acc ->
              if Map.has_key?(values, module) do
                update_components(
                  node_id_str,
                  module,
                  accessible,
                  data_report,
                  selected,
                  shown,
                  node,
                  layout
                )

                accumulate_card_update(acc, module, accessible, data_report)
              else
                acc
              end
            end)

          socket
          |> maybe_assign(acc.status_changed?, :status_map, acc.status_map)
          |> maybe_assign(acc.status_changed?, :card_statuses, acc.card_statuses)
          |> maybe_assign(acc.values_changed?, :card_values, acc.card_values)
          |> maybe_assign(acc.polls_changed?, :card_pollintervals, acc.card_pollintervals)

        _ ->
          socket
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:plot_data, batch}, socket) do
    %{
      current_node: node,
      selected_module: selected,
      plot_param: plot_param,
      node_layout: layout
    } = socket.assigns

    spark_adds = collect_spark_adds(node, batch, layout.sparkline_series)
    push_selected_plot_data(node, selected, plot_param, batch)
    push_activity_status(node, selected, plot_param, batch)

    socket =
      if spark_adds == %{},
        do: socket,
        else: push_event(socket, "live-trends-add", spark_adds)

    {:noreply, socket}
  end

  # recording of the node stopped or resumed: the open plot breaks its lines
  def handle_info({:recording, kind, ms, reason}, socket) do
    %{current_node: node, selected_module: selected, plot_param: plot_param} = socket.assigns

    if node && selected do
      send_update(SecantServiceWeb.Components.HistoryDB,
        id: plot_id(node, selected, plot_param),
        recording: {kind, ms, reason}
      )
    end

    {:noreply, socket}
  end

  def handle_info({:acquisition_cycle, uuid, cycle_id}, socket) do
    %{current_node: node, selected_module: selected, plot_param: plot_param} = socket.assigns

    if match?(%{uuid: ^uuid}, node) and selected != nil and plot_param in [nil, "value"] do
      send_update(SecantServiceWeb.Components.HistoryDB,
        id: plot_id(node, selected, plot_param),
        acquisition_update: cycle_id
      )
    end

    {:noreply, socket}
  end

  defp maybe_assign(socket, true, key, val), do: assign(socket, key, val)
  defp maybe_assign(socket, false, _key, _val), do: socket

  defp collect_spark_adds(nil, _batch, _sparkline_series), do: %{}

  defp collect_spark_adds(node, batch, sparkline_series) do
    Enum.reduce(batch, %{}, fn {module, accessible, data_report}, acc ->
      if accessible in Map.get(sparkline_series, module, []) do
        merge_spark_points(acc, node, module, accessible, Sparkline.to_points(data_report))
      else
        acc
      end
    end)
  end

  defp merge_spark_points(acc, _node, _module, _accessible, []), do: acc

  defp merge_spark_points(acc, node, module, accessible, points) do
    id = DashboardComponents.sparkline_id(node, module)

    Map.update(acc, id, %{accessible => points}, fn existing ->
      Map.update(existing, accessible, points, &(&1 ++ points))
    end)
  end

  defp push_selected_plot_data(node, selected, plot_param, batch)
       when node != nil and selected != nil do
    for {^selected, accessible, data_report} <- batch do
      send_update(SecantServiceWeb.Components.HistoryDB,
        id: plot_id(node, selected, plot_param),
        value_update: data_report,
        parameter: accessible
      )
    end
  end

  defp push_selected_plot_data(_node, _selected, _plot_param, _batch), do: :ok

  defp accumulate_card_update(acc, module, "status", data_report) do
    %{
      acc
      | status_map: Map.put(acc.status_map, module, status_level(data_report)),
        card_statuses: Map.put(acc.card_statuses, module, data_report),
        status_changed?: true
    }
  end

  defp accumulate_card_update(acc, module, "value", data_report) do
    %{
      acc
      | card_values: Map.put(acc.card_values, module, data_report),
        values_changed?: true
    }
  end

  defp accumulate_card_update(acc, module, "pollinterval", data_report) do
    case ValueFreshness.pollinterval_ms(data_report) do
      nil ->
        %{
          acc
          | card_pollintervals: Map.delete(acc.card_pollintervals, module),
            polls_changed?: true
        }

      ms ->
        %{
          acc
          | card_pollintervals: Map.put(acc.card_pollintervals, module, ms),
            polls_changed?: true
        }
    end
  end

  defp accumulate_card_update(acc, _module, _accessible, _data_report), do: acc

  @impl true
  def handle_event("toggle-conn-state", _unsigned_params, socket) do
    with %{node_id: node_id} <- socket.assigns.current_node,
         %{node_id: node_id, active: active} <- socket.assigns.active_nodes[node_id] do
      Task.Supervisor.start_child(SecantService.TaskSupervisor, fn ->
        if active, do: NodeStatem.deactivate(node_id), else: NodeStatem.activate(node_id)
      end)
    end

    {:noreply, socket}
  end

  @impl true
  def handle_event("toggle_hidden", %{"group" => id}, socket) do
    hidden = socket.assigns.hidden_groups

    updated =
      case members_of_group(socket, id) do
        [] ->
          hidden

        [member | _] ->
          key = NodeGroups.key(member)

          if MapSet.member?(hidden, key),
            do: MapSet.delete(hidden, key),
            else: MapSet.put(hidden, key)
      end

    {:noreply, assign(socket, :hidden_groups, updated)}
  end

  @impl true
  def handle_event("ask_close", params, socket) do
    members =
      case params do
        %{"node" => address} -> Enum.filter(members(socket), &(&1.address == address))
        %{"group" => id} -> members_of_group(socket, id)
        %{"all" => _} -> members(socket)
        _ -> []
      end

    {:noreply,
     assign(socket, :close_request, close_request(members, socket.assigns.hidden_groups))}
  end

  @impl true
  def handle_event("cancel_close", _params, socket),
    do: {:noreply, assign(socket, :close_request, nil)}

  @impl true
  def handle_event("confirm_close", _params, socket) do
    if request = socket.assigns.close_request,
      do: NodeManager.close_nodes(Enum.map(request.members, & &1.node_id))

    {:noreply, assign(socket, :close_request, nil)}
  end

  # One of the nodes in the dialog. The dialog stays open and drops the node
  # once it is closed.
  @impl true
  def handle_event("close_one", %{"node" => address}, socket) do
    with %{members: members} <- socket.assigns.close_request,
         %{node_id: node_id} <- Enum.find(members, &(&1.address == address)) do
      NodeManager.close_nodes([node_id])
    end

    {:noreply, socket}
  end

  @impl true
  def handle_event("node-select", %{"pstopic" => new_pubsub_topic}, socket) do
    Logger.debug("Switching to node with pubsub topic: #{new_pubsub_topic}")

    # A patch, not a navigate: handle_params switches the node, and the page
    # state that is not per node (the hidden groups) survives the switch.
    {:noreply, patch(socket, ~p"/dashboard?node=#{new_pubsub_topic}")}
  end

  @impl true
  def handle_event("select_module", %{"module" => module}, socket) do
    case socket.assigns.current_node do
      %{host: host, port: port} ->
        {:noreply,
         socket
         |> patch(~p"/dashboard?node=#{"#{host}:#{port}"}&module=#{module}")
         |> push_event("reveal-panel", %{id: "inspector"})}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_event("plot_parameter", %{"param" => param}, socket) do
    plot_param = if param in ["", socket.assigns.plot_param], do: nil, else: param
    {:noreply, assign(socket, :plot_param, plot_param)}
  end

  @impl true
  def handle_event("open_connect_modal", _params, socket) do
    if Recording.accepts_nodes?(),
      do:
        {:noreply,
         assign(socket,
           show_connect_modal: true,
           connect_error: nil,
           connecting: nil,
           connect_ref: nil,
           connect_input: %{}
         )},
      else: {:noreply, refuse(socket)}
  end

  @impl true
  def handle_event("close_connect_modal", _params, socket) do
    {:noreply,
     assign(socket,
       show_connect_modal: false,
       connect_error: nil,
       connecting: nil,
       connect_ref: nil,
       connect_input: %{}
     )}
  end

  @scan_window_ms 3_000

  def handle_event("trigger-node-scan", _params, %{assigns: %{scanning: nil}} = socket) do
    if Recording.accepts_nodes?() do
      Logger.debug("Triggering node scan...")
      NodeDiscover.scan()
      known = socket.assigns.active_nodes |> Map.keys() |> MapSet.new()
      Process.send_after(self(), {:scan_done, known}, @scan_window_ms)
      {:noreply, assign(socket, :scanning, known)}
    else
      {:noreply, refuse(socket)}
    end
  end

  def handle_event("trigger-node-scan", _params, socket), do: {:noreply, socket}

  @connect_timeout_ms 20_000

  def handle_event("connect-node", params, socket) do
    if Recording.accepts_nodes?(),
      do: connect_node_at(params, socket),
      else: {:noreply, refuse(socket)}
  end

  defp refuse(socket),
    do:
      put_timed_flash(
        socket,
        :error,
        "The known nodes are still being started. Try again in a moment."
      )

  defp connect_node_at(params, socket) do
    host = String.trim(params["host"] || "")
    port = String.trim(params["port"] || "")
    # rendered back into the form, so an error doesn't wipe what was typed
    socket = assign(socket, :connect_input, %{"host" => host, "port" => port})

    case parse_node_param("#{host}:#{port}") do
      {:ok, {host_cl, port_num}} ->
        address = "#{host_cl}:#{port_num}"

        case NodeSupervisor.start_child(%{
               host: host_cl,
               port: port_num,
               manual: true,
               reconnect_backoff: 5000
             }) do
          {:ok, _pid} ->
            ref = make_ref()
            Process.send_after(self(), {:connect_timeout, ref}, @connect_timeout_ms)
            {:noreply, assign(socket, connecting: address, connect_ref: ref, connect_error: nil)}

          {:error, {:already_started, _pid}} ->
            {:noreply, assign(socket, :connect_error, "#{address} is already in the node list.")}

          {:error, reason} ->
            {:noreply,
             assign(socket, :connect_error, "Could not connect to #{address}: #{inspect(reason)}")}
        end

      :error ->
        {:noreply, assign(socket, :connect_error, "Enter a host and a port between 1 and 65535.")}
    end
  end

  defp drop_node(socket, node_id) do
    {closed, active_nodes} = Map.pop(socket.assigns.active_nodes, node_id)
    socket = socket |> assign(:active_nodes, active_nodes) |> drop_close_request([node_id])

    cond do
      closed != nil and node_id == socket.assigns.selected_node_id ->
        leave_later(socket, closed)

      leaving = socket.assigns.leaving ->
        leave_later(socket, leaving.node)

      true ->
        socket
    end
  end

  defp members(socket), do: NodeGroups.from_nodes(socket.assigns.active_nodes)

  # `id` comes from the page and is only compared, never decoded
  defp members_of_group(socket, id),
    do: Enum.filter(members(socket), &(NodeGroups.dom_id(NodeGroups.key(&1)) == id))

  # Closing a group removes its nodes one by one. Switching after each would
  # load node after node only to leave it again, so the page waits for a pause.
  @leave_after_ms 200

  defp leave_later(socket, closed) do
    leaving = socket.assigns.leaving
    if leaving, do: Process.cancel_timer(leaving.timer)

    socket =
      assign(socket, :leaving, %{
        node: closed,
        # already waiting: the result of closing may have arrived meanwhile
        message:
          if(leaving, do: leaving.message, else: "Node #{closed.pubsub_topic} was closed."),
        timer: Process.send_after(self(), :leave_closed, @leave_after_ms)
      })

    if socket.assigns.active_nodes == %{}, do: leave_closed(socket), else: socket
  end

  defp drop_close_request(socket, node_ids),
    do: assign(socket, :close_request, drop_from_request(socket.assigns.close_request, node_ids))

  # Switches from the closed node on screen to the primary node of its group,
  # or the default node, or clears the page.
  defp leave_closed(%{assigns: %{leaving: nil}} = socket), do: socket

  defp leave_closed(%{assigns: %{leaving: %{node: closed} = leaving}} = socket) do
    Process.cancel_timer(leaving.timer)
    %{active_nodes: active_nodes, selected_node_id: selected} = socket.assigns
    socket = assign(socket, :leaving, nil)

    # the user chose another node meanwhile, or this one was found again
    if selected != closed.node_id or is_map_key(active_nodes, selected) do
      socket
    else
      # a patch clears the flash, so what was said already is said again
      socket |> put_timed_flash(:info, leaving.message) |> switch_from(closed)
    end
  end

  defp switch_from(socket, closed) do
    [closed] = NodeGroups.from_nodes(%{closed.node_id => closed})
    group = Enum.filter(members(socket), &(NodeGroups.key(&1) == NodeGroups.key(closed)))

    next =
      if group == [],
        do: socket |> Model.from_socket() |> Model.get_default_node_id(),
        else: NodeGroups.primary(group, nil).node_id

    if next,
      do: patch(socket, ~p"/dashboard?node=#{Topics.node_address(next)}"),
      else: socket |> clear_node() |> patch(~p"/dashboard")
  end

  defp clear_node(socket) do
    if node = socket.assigns.current_node, do: unsubscribe_from_node(node.node_id)

    socket
    |> Model.to_socket(%{Model.from_socket(socket) | current_node: nil, values: nil})
    |> sync_acquisition_subscription()
    |> assign_systems()
    |> assign_node_layout()
    |> assign_card_snapshots(nil)
    |> assign(selected_module: nil, plot_param: nil, selected_node_id: nil)
  end

  # Ends this tab's attempt. The error goes next to the form when one is on
  # screen (the modal, or inline while no node is listed), else into a flash.
  defp fail_connect(socket, message) do
    socket = assign(socket, connecting: nil, connect_ref: nil)

    if socket.assigns.show_connect_modal or socket.assigns.active_nodes == %{},
      do: assign(socket, :connect_error, message),
      else: put_lasting_error(socket, message)
  end

  defp pubsubtopic_to_node_id(pubsub_topic) do
    {:ok, node_id} = parse_node_param(pubsub_topic)
    node_id
  end

  # The module rail and generic/acquisition card status and hero values are
  # updated in one batched LiveView diff via keyed comprehensions; only custom
  # system cards, writable targets, acquisition goals and the open inspector
  # use stateful LiveComponents.
  defp update_components(
         node_id_str,
         module,
         accessible,
         data_report,
         selected,
         shown,
         node,
         layout
       ) do
    custom? = MapSet.member?(layout.custom_card_modules, module)
    update_cards(node_id_str, module, accessible, data_report, custom?, layout)

    if card_route(shown, module, accessible) do
      send_update(SecantServiceWeb.Components.ParameterValueDisplay,
        id: "module_dash:" <> node_id_str <> ":" <> module <> ":" <> accessible,
        value_update: data_report
      )
    end

    if module == selected do
      update_inspector(node_id_str, module, accessible, data_report)
    end

    if accessible == "pollinterval" do
      update_pollinterval(node_id_str, module, data_report, selected, shown, node, custom?)
    end
  end

  defp update_pollinterval(node_id_str, module, data_report, selected, shown, node, custom?) do
    if custom? do
      send_update(SecantServiceWeb.Components.ParameterValueDisplay,
        id: "module_dash:" <> node_id_str <> ":" <> module <> ":value",
        pollinterval_update: data_report
      )
    end

    for {^module, param} <- shown, param not in ["value", "target", "status"] do
      send_update(SecantServiceWeb.Components.ParameterValueDisplay,
        id: "module_dash:" <> node_id_str <> ":" <> module <> ":" <> param,
        pollinterval_update: data_report
      )
    end

    if module == selected do
      case selected_module(node, module) do
        %{parameters: params} ->
          for param <- params, param.name != "status" do
            send_update(SecantServiceWeb.Components.ParameterValueDisplay,
              id: "parameter_value:" <> node_id_str <> ":" <> module <> ":" <> param.name,
              pollinterval_update: data_report
            )
          end

        _ ->
          :ok
      end
    end
  end

  @doc """
  Whether a reading of `module`'s `param` goes to a custom system card's
  display (`module_dash:…:<param>`): when a matched card shows it (`shown`,
  see `SecantServiceWeb.Systems.shown_parameters/1`) and `update_cards/6`
  doesn't already send it there, which it does for `value` and `target` only.
  """
  def card_route(_shown, _module, param) when param in ["value", "target"], do: false
  def card_route(shown, module, param), do: MapSet.member?(shown, {module, param})

  defp update_cards(node_id_str, module, "status", data_report, true, _layout) do
    send_update(SecantServiceWeb.Components.ModuleIndicator,
      id: "module_indicator_mod:" <> node_id_str <> ":" <> module,
      value_update: data_report
    )
  end

  defp update_cards(node_id_str, module, "value", data_report, custom?, layout) do
    if MapSet.member?(layout.acq_goal_modules, module),
      do: update_acquisition_goal(node_id_str, module, "value", data_report)

    if custom? do
      send_update(SecantServiceWeb.Components.ParameterValueDisplay,
        id: "module_dash:" <> node_id_str <> ":" <> module <> ":value",
        value_update: data_report
      )
    end
  end

  defp update_cards(node_id_str, module, "target", data_report, custom?, layout) do
    if custom? or MapSet.member?(layout.target_card_modules, module) do
      send_update(SecantServiceWeb.Components.ParameterValueDisplay,
        id: "module_dash:" <> node_id_str <> ":" <> module <> ":target",
        value_update: data_report
      )
    end
  end

  defp update_cards(node_id_str, module, accessible, data_report, _custom?, layout)
       when accessible in ["goal", "goal_enable"] do
    if MapSet.member?(layout.acq_goal_modules, module),
      do: update_acquisition_goal(node_id_str, module, accessible, data_report)
  end

  defp update_cards(_node_id_str, _module, _accessible, _data_report, _custom?, _layout), do: :ok

  defp update_inspector(node_id_str, module, accessible, data_report) do
    if accessible == "status" do
      send_update(SecantServiceWeb.Components.ModuleIndicator,
        id: "module_indicator_insp:" <> node_id_str <> ":" <> module,
        value_update: data_report
      )
    end

    send_update(SecantServiceWeb.Components.ParameterValueDisplay,
      id: "parameter_value:" <> node_id_str <> ":" <> module <> ":" <> accessible,
      value_update: data_report
    )
  end

  # The status of the open channel's controller, for its plot's activity
  # strip (`SecantService.PlotDB.Activity`); only the plot of its value has one.
  defp push_activity_status(node, selected, plot_param, batch)
       when node != nil and selected != nil and plot_param in [nil, "value"] do
    with true <- Enum.any?(batch, &match?({_module, "status", _reports}, &1)),
         %{} = module <- selected_module(node, selected),
         %{controller: controller} <- Acquisition.activity_source(module, node.modules),
         [_ | _] = reports <-
           for({^controller, "status", reports} <- batch, report <- reports, do: report) do
      send_update(SecantServiceWeb.Components.HistoryDB,
        id: plot_id(node, selected, plot_param),
        activity_status: reports
      )
    end
  end

  defp push_activity_status(_node, _selected, _plot_param, _batch), do: nil

  # goal progress on the acquisition channel tiles
  defp update_acquisition_goal(node_id_str, module, param, data_report) do
    send_update(AcquisitionGoal,
      id: AcquisitionGoal.id(node_id_str, module),
      param: param,
      value_update: data_report
    )
  end

  defp put_timed_flash(socket, type, message) do
    ref = make_ref()
    Process.send_after(self(), {:clear_flash, type, ref}, 5000)

    socket
    |> update(:flash_timers, &Map.put(&1, type, ref))
    |> put_flash(type, message)
  end

  # Below those that are still there, one per line: a failed stop must not
  # go because another command failed after it.
  defp put_lasting_error(socket, message) do
    message = String.replace(message, ~r/\s*\n\s*/, " ")
    lines = String.split(lasting_error(socket) || "", "\n", trim: true)

    socket
    |> update(:flash_timers, &Map.delete(&1, :error))
    |> put_flash(:error, Enum.join(List.delete(lines, message) ++ [message], "\n"))
  end

  defp lasting_error(%{assigns: %{flash: flash, flash_timers: timers}}),
    do: if(not is_map_key(timers, :error), do: Phoenix.Flash.get(flash, :error))

  # a patch clears the flash: an error that stays is put there again
  defp patch(socket, to) do
    socket =
      case lasting_error(socket) do
        nil -> socket
        message -> put_flash(socket, :error, message)
      end

    push_patch(socket, to: to)
  end
end
