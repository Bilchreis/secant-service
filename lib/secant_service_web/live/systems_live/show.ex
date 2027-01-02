defmodule SecantServiceWeb.SystemsLive.Show do
  @moduledoc """
  The live view of one SECoP system, of a node or, at `/distributed/<path>`, of a distributed
  system, `path` being its root name and the roles down to a subsystem (`hotel.slot1`).

  Events of the browser (`sv_validate`, `sv_write`, `sv_command`) only name a target. What may be
  written or run comes from the match: the view has to declare it, and its node has to be connected.
  A write is sent from a task, which asks the page right before whether it still owns it.

  Nodes coming and going change the tabs, never the system on screen. A distributed system is
  matched again in place; writes and drafts of the nodes that did not change stay. The address of a
  node's part of an assembled system leads to the assembled one, but a page that is already open
  stays, for the sake of what the user is doing on it, and links there.

  While the nodes of a distributed system are in conflict
  (`SecantServiceWeb.DistributedSystems.lock/3`), nothing but `stop` is sent.
  """
  use SecantServiceWeb, :live_view

  on_mount SecantServiceWeb.SystemsLive.Forget
  on_mount SecantServiceWeb.LiveTrends
  on_mount SecantServiceWeb.NodeOperations

  import SecantServiceWeb.SystemViewComponents.Pages
  import SecantServiceWeb.SystemViewComponents.Screen

  require Logger

  alias SecantClient.NodeStatem
  alias SecantService.ClientEvents
  alias SecantService.ClientNode
  alias SecantService.NodeControl
  alias SecantService.NodeValues
  alias SecantService.Topics
  alias SecantService.ValuePath
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.NodeOperations
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.Pages
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.SystemViewComponents.SystemNav, as: Nav
  alias SecantServiceWeb.ValueFormat
  alias SecantServiceWeb.ValueFreshness

  @impl true
  def mount(params, _session, socket) do
    {address, local_name} = named(socket.assigns.live_action, params)

    socket =
      socket
      |> assign(:page_title, local_name)
      |> assign(:address, address)
      |> assign(:local_name, local_name)
      |> assign(:node, nil)
      |> assign(:match, nil)
      |> assign(:pages, nil)
      # already here for a redirect to the assembled system
      |> assign(:wanted_page, Pages.wanted(params))
      |> assign(:sys, nil)
      |> assign(:index, %{})
      |> assign(:poll_index, %{})
      |> assign(:xy_plots, %{})
      |> assign(:xy_acq_plots, %{})
      |> assign(:acq_cycles_uuid, nil)
      |> assign(:sent, %{})
      |> assign(:connected, false)
      |> assign(:nav_own, [])
      |> assign(:nav_parts, [])
      |> assign(:nav_others, %{})
      |> assign(:nav, [])
      |> assign(:nav_current, nil)
      |> assign(:namesakes?, false)
      |> assign(:distributed?, socket.assigns.live_action == :distributed)
      |> assign(:listed, nil)
      |> assign(:conflict, nil)
      |> assign(:sessions, %{})
      # the last context while the view cannot open
      |> assign(:kept, nil)
      # the sessions whose values are still awaited, with the readings that came meanwhile
      |> assign(:slow, %{})
      |> assign(:lacking, nil)
      |> assign(:assembled, nil)
      |> assign(:nav_address, nil)

    node_id =
      case Topics.parse_node_address(address) do
        {:ok, node_id} -> node_id
        :error -> nil
      end

    if connected?(socket), do: subscribe(node_id)

    socket =
      socket
      |> assign(:node_id, node_id)
      |> assign(:distributed, DistributedSystems.list())
      |> assign(:status, :unknown_node)

    socket =
      if node_id != nil or socket.assigns.distributed?, do: load(socket), else: socket

    if path = socket.assigns.assembled,
      do: {:ok, to_assembled(socket, path)},
      else: {:ok, load_nav_others(socket)}
  end

  # back and forward in the browser can bring the address of another system
  @impl true
  def handle_params(params, _uri, socket) do
    page = Pages.wanted(params)

    {address, local_name} = named(socket.assigns.live_action, params)

    if {address, local_name} == {socket.assigns.address, socket.assigns.local_name} do
      {:noreply, assign(socket, :wanted_page, page)}
    else
      to = SystemNav.view_path(address, local_name, Pages.query(page))
      {:noreply, push_navigate(socket, to: to, replace: true)}
    end
  end

  # the address and name of the system in the route
  defp named(:distributed, %{"path" => path}), do: {DistributedSystems.address(), path}
  defp named(_show, %{"node" => address, "local_name" => name}), do: {address, name}

  # before the snapshot, so no update falls in between
  defp subscribe(node_id) do
    if node_id do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.processed_values(node_id))
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.plot_data(node_id))
      ClientEvents.subscribe([:state_change, :new_node])
    end

    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_nav())
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.distributed_systems())
  end

  defp load(%{assigns: %{distributed?: true}} = socket),
    do: socket |> load_distributed() |> assign_conflict()

  defp load(socket), do: socket |> load_node() |> assign_conflict()

  defp assign_conflict(socket) do
    conflict = conflict(socket)
    sys = socket.assigns.sys
    assign(socket, conflict: conflict, sys: sys && %{sys | locked?: conflict != nil})
  end

  defp conflict(socket) do
    %{address: address, node: node, local_name: local_name} = socket.assigns
    DistributedSystems.lock(address, node, local_name)
  end

  defp load_node(socket) do
    node_id = socket.assigns.node_id

    case NodeValues.get_snapshot(node_id) do
      {:ok, {node, values}} ->
        views = Systems.views(node)

        socket =
          socket
          |> forget_xy_plots(node.uuid)
          |> sync_acquisition_subscription(node.uuid)
          |> assign(:sessions, %{node_id => node.uuid})

        case Map.get(views, socket.assigns.local_name) do
          nil ->
            socket
            |> assign(:node, node)
            |> assign(:match, nil)
            |> assign(:sys, nil)
            |> assign(:status, :no_view)
            |> assign(:lacking, Systems.lacking(node, socket.assigns.local_name))
            |> assign_assembled_path()
            |> assign_own_nav(node, views, connection(node_id, node.uuid))

          match ->
            connection = connection(node_id, node.uuid)

            sys =
              match
              |> Context.new(node)
              |> Map.put(:values, initial_values(match, values))
              |> Map.put(:poll_intervals, initial_poll_intervals(match, values))
              |> Map.put(:writable?, connection.online?)
              |> Map.put(
                :subsystems,
                subsystem_paths(node, socket.assigns.address, match.local_name, views)
              )

            socket
            |> assign(:node, node)
            |> assign(:match, match)
            |> assign(:pages, Systems.view_pages(match))
            |> assign(:sys, sys)
            |> assign(:index, index(match))
            |> assign(:poll_index, poll_index(match))
            |> assign(:connected, connection.online?)
            |> assign(:status, :ok)
            |> assign_assembled_path()
            |> assign_own_nav(node, views, connection)
        end

      {:error, _} ->
        status =
          if ClientNode.last_state(node_id) == :error, do: :unknown_node, else: :starting

        assign(socket, :status, status)
    end
  end

  defp subsystem_paths(node, address, local_name, views) do
    for {role_path, name} <- SecantService.Systems.subsystem_paths(node, local_name),
        is_map_key(views, name),
        into: %{},
        do: {role_path, SystemNav.view_path(address, name)}
  end

  # the path in the assembled system that the system on screen is a node's part of
  defp assign_assembled_path(%{assigns: %{node: node}} = socket) when node != nil do
    %{distributed: distributed, address: address, local_name: local_name} = socket.assigns
    assembled = DistributedSystems.assembled(distributed, address, node)
    assign(socket, :assembled, Map.get(assembled, local_name))
  end

  defp assign_assembled_path(socket), do: socket

  defp to_assembled(socket, path),
    do: push_navigate(socket, to: assembled_path(path, socket.assigns.wanted_page))

  defp assembled_path(path, page),
    do: SystemNav.view_path(DistributedSystems.address(), path, Pages.query(page))

  # a page without a view has nothing to lose
  defp leave_part(%{assigns: %{sys: nil, assembled: path}} = socket) when path != nil,
    do: to_assembled(socket, path)

  defp leave_part(socket), do: socket

  defp load_distributed(socket) do
    path = socket.assigns.local_name

    case DistributedSystems.fetch(DistributedSystems.root(path)) do
      {:ok, listed, assembly} ->
        # before their values are read, so no update falls in between
        socket = socket |> assign(:listed, listed) |> follow(listed.contributors)

        assign_assembled(
          socket,
          listed,
          assembly,
          DistributedSystems.view(assembly, path, listed.left)
        )

      :error ->
        socket
        |> keep_context()
        |> follow([])
        |> assign(listed: nil, match: nil, pages: nil, sys: nil, status: :unknown_node)
    end
  end

  # none of its nodes is running
  defp assign_assembled(socket, _listed, nil, nil) do
    socket
    |> keep_context()
    |> assign(match: nil, pages: nil, sys: nil, lacking: nil, status: :off)
  end

  defp assign_assembled(socket, listed, assembly, nil) do
    lacking =
      if listed.problems == [], do: Systems.lacking(assembly.node, socket.assigns.local_name)

    socket
    |> keep_context()
    |> assign(match: nil, pages: nil, sys: nil, lacking: lacking)
    |> assign(:status, if(listed.problems == [], do: :no_view, else: :invalid))
  end

  defp assign_assembled(socket, listed, assembly, match) do
    {values, slow, socket} = contributions(socket, listed.contributors)
    before = writing(socket)
    page = %{host: DistributedSystems.address(), port: nil, uuid: "distributed"}
    views = for %{view?: true, local_name: path} <- listed.rows, into: %{}, do: {path, true}

    sys =
      match
      |> Context.new_distributed(page)
      |> Map.put(:values, initial_values(match, values))
      |> Map.put(:poll_intervals, initial_poll_intervals(match, values))
      |> Map.put(
        :subsystems,
        subsystem_paths(assembly.node, socket.assigns.address, match.local_name, views)
      )
      |> keep_values(before, slow)
      |> keep_writes(before)

    socket
    |> assign(:kept, nil)
    |> assign(:match, match)
    |> assign(:pages, Systems.view_pages(match))
    |> assign(:sys, sys)
    |> assign(:index, index(match))
    |> assign(:poll_index, poll_index(match))
    |> assign(:status, :ok)
    |> assign_connections()
  end

  @snapshot_timeout_ms Application.compile_env(:secant_service, :snapshot_timeout, 1_000)

  # The values of the contributing sessions, `%{module_key => %{parameter => value}}`, and the
  # uuids of those that did not answer in time, which are asked again in the background. A node on
  # another session by now gives nothing: its new assembly is on its way.
  defp contributions(socket, contributors) do
    sessions = Enum.map(contributors, &{&1.node_id, &1.uuid})
    known_slow = Enum.filter(sessions, &is_map_key(socket.assigns.slow, &1))
    asked = sessions -- known_slow

    results =
      SecantService.TaskSupervisor
      |> Task.Supervisor.async_stream_nolink(
        asked,
        fn {node_id, _uuid} -> NodeValues.get_snapshot(node_id) end,
        timeout: @snapshot_timeout_ms,
        on_timeout: :kill_task,
        max_concurrency: max(length(asked), 1)
      )
      |> Enum.zip(asked)

    values =
      for {{:ok, {:ok, {%{uuid: uuid}, values}}}, {_, uuid}} <- results,
          {name, v} <- values,
          into: %{},
          do: {{uuid, name}, v}

    slow = for {result, session} <- results, not match?({:ok, {:ok, _}}, result), do: session

    socket =
      slow
      |> Enum.reduce(socket, &ask_again(&2, &1))
      |> assign(:slow, Map.merge(Map.new(slow, &{&1, %{}}), socket.assigns.slow))

    {values, for({_, uuid} <- known_slow ++ slow, do: uuid), socket}
  end

  defp ask_again(socket, {node_id, uuid} = session) do
    start_async(socket, {:slow_node, session}, fn ->
      with {:ok, {%{uuid: ^uuid}, values}} <- NodeValues.get_snapshot(node_id),
           do: {:values, values}
    end)
  end

  # `values` of a session as a batch of readings
  defp batch(uuid, values) do
    for {module, params} <- values,
        {param, value} <- params,
        value != nil,
        into: %{},
        do: {{{uuid, module}, param}, value}
  end

  # what the page showed of the `slow` sessions
  defp keep_values(sys, before, slow) when before == nil or slow == [], do: sys

  defp keep_values(sys, before, slow) do
    slow? = fn role ->
      is_map_key(sys.nodes, role) and sys.nodes[role].uuid in slow and
        same_node?(sys, before, role)
    end

    values = Map.filter(before.values, fn {{role, _param}, _} -> slow?.(role) end)
    polls = Map.filter(before.poll_intervals, fn {role, _} -> slow?.(role) end)

    %{
      sys
      | values: Map.merge(sys.values, values),
        poll_intervals: Map.merge(sys.poll_intervals, polls)
    }
  end

  # subscribes to the contributing sessions, and only to them
  defp follow(socket, contributors) do
    before = socket.assigns.sessions
    now = Map.new(contributors, &{&1.node_id, &1.uuid})
    gone = Map.to_list(before) -- Map.to_list(now)

    if connected?(socket) do
      for session <- gone,
          topic <- session_topics(session),
          do: Phoenix.PubSub.unsubscribe(SecantService.PubSub, topic)

      for session <- Map.to_list(now) -- Map.to_list(before),
          topic <- session_topics(session),
          do: Phoenix.PubSub.subscribe(SecantService.PubSub, topic)
    end

    socket
    |> assign(:sessions, now)
    |> assign(:slow, Map.drop(socket.assigns.slow, gone))
    |> forget_xy_plots_of(for {_node_id, uuid} <- gone, do: uuid)
  end

  defp wants_only?(wants, uuids),
    do: Enum.all?(wants, fn {_kind, {{uuid, _module}, _param}} -> uuid in uuids end)

  # a plot of theirs that is still on the page registers again
  defp forget_xy_plots_of(socket, []), do: socket

  defp forget_xy_plots_of(socket, uuids) do
    of_gone? = fn {_id, wants} ->
      Enum.any?(wants, fn {_kind, {{uuid, _module}, _param}} -> uuid in uuids end)
    end

    plots = Map.reject(socket.assigns.xy_plots, of_gone?)

    socket
    |> assign(:xy_plots, plots)
    |> assign(:xy_acq_plots, Map.take(socket.assigns.xy_acq_plots, Map.keys(plots)))
  end

  defp session_topics({node_id, uuid}) do
    [
      Topics.processed_values(node_id),
      Topics.plot_data(node_id),
      Topics.acquisition_cycles(uuid)
    ]
  end

  # what is typed or being sent for the roles of nodes that did not change
  defp keep_writes(sys, nil), do: sys

  defp keep_writes(sys, before) do
    kept? = fn {target, _} -> same_node?(sys, before, target_role(target)) end

    %{sys | writes: Map.filter(before.writes, kept?), drafts: Map.filter(before.drafts, kept?)}
  end

  defp same_node?(sys, before, role),
    do: is_map_key(sys.nodes, role) and sys.nodes[role] == before.nodes[role]

  # for when the view can open again
  defp keep_context(socket), do: assign(socket, :kept, writing(socket))

  # the context with the writes and drafts
  defp writing(socket), do: socket.assigns.sys || socket.assigns.kept

  defp put_writing(socket, sys),
    do: assign(socket, if(socket.assigns.sys, do: :sys, else: :kept), sys)

  defp target_role({role, _param, _path}) when is_binary(role), do: role
  defp target_role(target), do: elem(target, 1)

  defp assign_connections(%{assigns: %{sys: sys, listed: listed}} = socket)
       when sys != nil and listed != nil do
    connected = for %{connected?: true, uuid: uuid} <- listed.contributors, do: uuid

    offline =
      for {role, node} <- sys.nodes, node.uuid not in connected, into: MapSet.new(), do: role

    socket
    |> assign(:connected, DistributedSystems.complete?(listed))
    |> assign(:sys, %{sys | writable?: connected != [], offline: offline})
  end

  defp assign_connections(socket), do: socket

  # the system on screen is matched again only when another set of sessions makes it up
  defp update_distributed(socket) do
    list = DistributedSystems.list()
    socket = assign(socket, :distributed, list)

    socket =
      if socket.assigns.distributed? do
        root = DistributedSystems.root(socket.assigns.local_name)
        before = socket.assigns.listed
        listed = Enum.find(list, &(&1.root == root))

        if listed != nil and before != nil and made_up_of(listed) == made_up_of(before),
          do: socket |> assign(:listed, listed) |> assign_connections(),
          else: load(socket)
      else
        socket |> assign_assembled_path() |> update_own_parts() |> leave_part()
      end

    socket |> assign_conflict() |> assign_nav()
  end

  defp made_up_of(listed) do
    {
      listed.root,
      Enum.map(listed.contributors, &{&1.node_id, &1.uuid}),
      listed.problems,
      listed.left,
      for(%{view?: true, local_name: path} <- listed.rows, do: path)
    }
  end

  # the rail counts what the node's own systems share with its parts under its own
  defp update_own_parts(%{assigns: %{node: node}} = socket) when node != nil do
    if own_parts(socket) == socket.assigns.nav_parts do
      socket
    else
      connection = connection(socket.assigns.node_id, node.uuid)
      assign_own_nav(socket, node, Systems.views(node), connection)
    end
  end

  defp update_own_parts(socket), do: socket

  defp own_parts(socket),
    do: DistributedSystems.parts(socket.assigns.distributed, socket.assigns.address)

  # x–y plot ids contain the uuid: with another one the plots mount anew and register again
  defp forget_xy_plots(%{assigns: %{node: %{uuid: uuid}}} = socket, uuid), do: socket

  defp forget_xy_plots(socket, _uuid),
    do: socket |> assign(:xy_plots, %{}) |> assign(:xy_acq_plots, %{})

  defp sync_acquisition_subscription(%{assigns: %{acq_cycles_uuid: uuid}} = socket, uuid),
    do: socket

  defp sync_acquisition_subscription(socket, next_uuid) do
    prev_uuid = socket.assigns[:acq_cycles_uuid]

    if connected?(socket) do
      if prev_uuid,
        do: Phoenix.PubSub.unsubscribe(SecantService.PubSub, Topics.acquisition_cycles(prev_uuid))

      if next_uuid,
        do: Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.acquisition_cycles(next_uuid))
    end

    assign(socket, :acq_cycles_uuid, next_uuid)
  end

  defp connection(node_id, uuid) do
    case ClientNode.last_state(node_id) do
      {:ok, client_state} -> SystemNav.connection(client_state, uuid)
      :error -> SystemNav.connection(nil, uuid)
    end
  end

  defp assign_own_nav(socket, node, views, connection) do
    address = Topics.node_address(socket.assigns.node_id)
    parts = own_parts(socket)

    socket
    |> assign(:nav_parts, parts)
    |> assign(:nav_own, SystemNav.node_entries(address, node, views, connection, parts))
    |> assign_nav()
  end

  # nil when the distributed system is gone
  defp nodes(distributed, root),
    do: Enum.find_value(distributed, &(&1.root == root && DistributedSystems.size(&1)))

  defp assign_nav(socket) do
    %{nav_own: own, nav_others: others, node_id: node_id} = socket.assigns
    %{distributed: distributed, local_name: local_name} = socket.assigns
    address = if node_id, do: Topics.node_address(node_id), else: socket.assigns.address
    of_nodes = own ++ Enum.flat_map(others, fn {_id, {_uuid, e}} -> e end)
    current = SystemNav.current(of_nodes, address, local_name)

    # a node's part of a distributed system has no tab, except on a page that was open before the
    # system was assembled
    hidden = DistributedSystems.hidden(distributed)

    of_nodes =
      Enum.reject(
        of_nodes,
        &(&1 != current and MapSet.member?(hidden, {&1.address, &1.local_name}))
      )

    entries = for(%{entry: %{} = entry} <- distributed, do: entry) ++ of_nodes
    entries = keep_current(socket, entries)

    socket
    |> assign(:nav_address, address)
    |> assign(:nav, SystemNav.tabs(entries, address))
    |> assign(:nav_current, nav_current(socket, entries, address))
    |> assign_namesakes()
  end

  # whether another node that is online has the same system under the same name
  defp assign_namesakes(%{assigns: %{nav: tabs, nav_current: current}} = socket) do
    tab =
      current && Enum.find(tabs, fn tab -> Enum.any?(tab.members, &(&1.key == current.key)) end)

    assign(socket, :namesakes?, tab != nil and tab.online_count > 1)
  end

  # a subsystem of a distributed system has no tab of its own
  defp nav_current(%{assigns: %{distributed?: true, local_name: path}}, entries, address) do
    key = SystemNav.key(address, DistributedSystems.root(path))
    Enum.find(entries, &(&1.key == key))
  end

  defp nav_current(socket, entries, address),
    do: SystemNav.current(entries, address, socket.assigns.local_name)

  # a distributed system without a view keeps its tab while its page is open
  defp keep_current(%{assigns: %{distributed?: true, nav_current: %{} = shown}}, entries) do
    if Enum.any?(entries, &(&1.key == shown.key)),
      do: entries,
      else: [%{shown | online?: false} | entries]
  end

  defp keep_current(_socket, entries), do: entries

  defp load_nav_others(socket) do
    {cached, missing} = SystemNav.Cache.snapshot(exclude: socket.assigns.node_id)

    socket =
      socket
      |> assign(:nav_others, cached)
      |> assign_nav()

    if connected?(socket) do
      Enum.reduce(missing, socket, &start_nav_node(&2, &1))
    else
      socket
    end
  end

  defp start_nav_node(socket, node_id) do
    start_async(socket, {:nav_node, node_id}, fn ->
      case SystemNav.Cache.fetch_node(node_id) do
        {:ok, nav} -> %{node_id => nav}
        :error -> %{}
      end
    end)
  end

  # without nodes whose services stopped or have another session by now
  defp put_nav_nodes(socket, found) do
    found =
      Map.filter(found, fn {node_id, {uuid, _entries}} ->
        running_uuid(node_id) == uuid
      end)

    socket
    |> assign(:nav_others, Map.merge(socket.assigns.nav_others, found))
    |> assign_nav()
  end

  defp running_uuid(node_id) do
    SecantService.NodeSupervisor.running_uuid(node_id)
  rescue
    ArgumentError -> nil
  end

  @impl true
  def handle_async({:nav_node, node_id}, {:ok, found}, socket) do
    # read again, as the reply may be older than an update that came meanwhile
    case SystemNav.Cache.get_node(node_id) do
      {:ok, nav} ->
        {:noreply, put_nav_nodes(socket, %{node_id => nav})}

      :not_running ->
        {:noreply, drop_nav_node(socket, node_id)}

      :cache_down ->
        {:noreply, if(map_size(found) == 0, do: socket, else: put_nav_nodes(socket, found))}

      :miss ->
        {:noreply, socket}
    end
  end

  # The readings that came while it was asked are newer than its answer. A view that cannot open
  # now asks again once it can.
  def handle_async({:slow_node, {_, uuid} = session}, {:ok, {:values, values}}, socket) do
    case Map.pop(socket.assigns.slow, session) do
      {nil, _slow} ->
        {:noreply, socket}

      {came, slow} ->
        socket = assign(socket, :slow, slow)

        {:noreply,
         if(socket.assigns.sys,
           do: apply_values(socket, Map.merge(batch(uuid, values), came)),
           else: socket
         )}
    end
  end

  def handle_async({:slow_node, session}, _not_yet, socket) do
    if is_map_key(socket.assigns.slow, session),
      do: Process.send_after(self(), {:ask_again, session}, @snapshot_timeout_ms)

    {:noreply, socket}
  end

  def handle_async(_name, {:exit, _reason}, socket), do: {:noreply, socket}

  defp drop_nav_node(socket, node_id) do
    socket
    |> assign(:nav_others, Map.delete(socket.assigns.nav_others, node_id))
    |> assign_nav()
  end

  defp initial_values(match, values) do
    for {role, params} <- match.reads,
        module = module_key(match, role),
        param <- params,
        processed = get_in(values, [module, param]),
        processed != nil,
        into: %{},
        do: {{role, param}, processed}
  end

  # the key of a role's module in values and batches
  defp module_key(match, role),
    do: Context.module_key(match, role, Map.fetch!(match.modules, role).name)

  defp initial_poll_intervals(match, values) do
    for {role, _module} <- match.modules,
        module = module_key(match, role),
        ms = ValueFreshness.pollinterval_ms(get_in(values, [module, "pollinterval"])),
        ms != nil,
        into: %{},
        do: {role, ms}
  end

  @doc """
  `%{{module_key, parameter} => [role_path]}` of what the view reads. A module can play several
  roles.
  """
  def index(match) do
    Enum.reduce(match.reads, %{}, fn {role, params}, acc ->
      module = module_key(match, role)

      Enum.reduce(params, acc, fn param, acc ->
        Map.update(acc, {module, param}, [role], &[role | &1])
      end)
    end)
  end

  @doc """
  `%{module_key => [role_path]}` of every matched role, as views need not declare `pollinterval`
  in `reads`.
  """
  def poll_index(match) do
    Enum.reduce(match.modules, %{}, fn {role, _module}, acc ->
      Map.update(acc, module_key(match, role), [role], &[role | &1])
    end)
  end

  @doc """
  Applies a batch of processed readings (`%{{module_key, parameter} => processed}`) to the view's
  `values`: `{:changed, values}`, or `:unchanged` when it has no news for the view.
  """
  def apply_batch(values, index, batch) do
    {values, changed?} =
      Enum.reduce(batch, {values, false}, fn {key, processed}, {values, changed?} ->
        Enum.reduce(Map.get(index, key, []), {values, changed?}, fn role, {values, changed?} ->
          slot = {role, elem(key, 1)}

          if Map.get(values, slot) == processed,
            do: {values, changed?},
            else: {Map.put(values, slot, processed), true}
        end)
      end)

    if changed?, do: {:changed, values}, else: :unchanged
  end

  @doc """
  Applies the `"pollinterval"` entries of a batch to `%{role_path => pollinterval_ms}`:
  `{:changed, poll_intervals}` or `:unchanged`.
  """
  def apply_poll_intervals(poll_intervals, poll_index, batch) do
    {updated, changed?} =
      Enum.reduce(batch, {poll_intervals, false}, fn
        {{module, "pollinterval"}, processed}, {acc, changed?} ->
          ms = ValueFreshness.pollinterval_ms(processed)

          Enum.reduce(Map.get(poll_index, module, []), {acc, changed?}, fn role,
                                                                           {acc, changed?} ->
            if Map.get(acc, role) == ms do
              {acc, changed?}
            else
              next = if is_nil(ms), do: Map.delete(acc, role), else: Map.put(acc, role, ms)
              {next, true}
            end
          end)

        _other, acc ->
          acc
      end)

    if changed?, do: {:changed, updated}, else: :unchanged
  end

  # A message of a session that was on screen before can still be queued: it ends in the last
  # clause.
  defguardp shown(socket, session)
            when :erlang.map_get(elem(session, 0), socket.assigns.sessions) == elem(session, 1)

  @impl true
  def handle_info({:value_updates, session, batch}, socket) when shown(socket, session) do
    %{slow: slow, sys: sys} = socket.assigns
    key = keys_of(socket, session)
    batch = Map.new(batch, fn {{module, param}, value} -> {{key.(module), param}, value} end)

    socket =
      case slow do
        %{^session => came} ->
          assign(socket, :slow, %{slow | session => Map.merge(came, batch)})

        _ ->
          socket
      end

    {:noreply, if(sys, do: apply_values(socket, batch), else: socket)}
  end

  def handle_info({:plot_data, session, batch}, %{assigns: %{sys: sys}} = socket)
      when sys != nil and shown(socket, session) do
    key = keys_of(socket, session)

    forward_plot_data(
      socket,
      for({module, param, reports} <- batch, do: {key.(module), param, reports})
    )

    {:noreply, socket}
  end

  # recording stopped or resumed: the plots break their lines
  def handle_info({:recording, {_, uuid} = session, event}, %{assigns: %{sys: sys}} = socket)
      when sys != nil and shown(socket, session) do
    for role <- Map.keys(sys.modules), Context.node(sys, role).uuid == uuid do
      send_update(SecantServiceWeb.Components.ModulePlot,
        id: Widgets.plot_id(uuid, role),
        recording: event
      )
    end

    {:noreply, socket}
  end

  # A plot registers again when its quantities change. None has to sign off: a send_update to a
  # plot that has left the page is dropped.
  def handle_info({:sv_xy_plot, id, wants}, socket) when is_binary(id) and is_map(wants),
    do: handle_info({:sv_xy_plot, id, wants, nil}, socket)

  def handle_info({:sv_xy_plot, id, wants, acq_session}, socket)
      when is_binary(id) and is_map(wants) do
    xy_acq_plots =
      if is_binary(acq_session),
        do: Map.put(socket.assigns.xy_acq_plots, id, acq_session),
        else: Map.delete(socket.assigns.xy_acq_plots, id)

    # not for a node that left meanwhile
    if not socket.assigns.distributed? or
         wants_only?(wants, Map.values(socket.assigns.sessions)),
       do:
         {:noreply,
          socket
          |> assign(:xy_plots, Map.put(socket.assigns.xy_plots, id, wants))
          |> assign(:xy_acq_plots, xy_acq_plots)},
       else: {:noreply, socket}
  end

  def handle_info({:acquisition_cycle, uuid, cycle_id}, %{assigns: %{sys: sys}} = socket)
      when sys != nil do
    for {role, _module} <- sys.modules,
        Context.node(sys, role).uuid == uuid,
        %{mode: :incremental} <- [Map.get(sys.acquisition_sources, module_key(sys, role))] do
      send_update(SecantServiceWeb.Components.ModulePlot,
        id: Widgets.plot_id(uuid, role),
        acquisition_update: cycle_id
      )
    end

    for {xy_id, ^uuid} <- socket.assigns.xy_acq_plots do
      send_update(SecantServiceWeb.Components.XYPlot,
        id: xy_id,
        acquisition_update: cycle_id
      )
    end

    {:noreply, socket}
  end

  def handle_info(:distributed_systems, socket), do: {:noreply, update_distributed(socket)}

  def handle_info({:ask_again, session}, socket) do
    if is_map_key(socket.assigns.slow, session),
      do: {:noreply, ask_again(socket, session)},
      else: {:noreply, socket}
  end

  def handle_info({:node_services_ready, node_id, uuid}, %{assigns: %{node_id: node_id}} = socket) do
    current = socket.assigns.node && socket.assigns.node.uuid
    {:noreply, if(uuid != current, do: socket |> load() |> leave_part(), else: socket)}
  end

  def handle_info(
        {:system_nav_updated, node_id, config_key, nav},
        %{assigns: %{node_id: own}} = socket
      )
      when node_id != own do
    if config_key == SystemNav.Cache.config_key() do
      {:noreply, put_nav_nodes(socket, %{node_id => nav})}
    else
      {:noreply, socket}
    end
  end

  # the own node's tabs are not in `nav_others`
  def handle_info({:system_nav_removed, node_id}, %{assigns: %{node_id: own}} = socket)
      when node_id != own,
      do: {:noreply, drop_nav_node(socket, node_id)}

  def handle_info(:system_nav_reset, socket),
    do: {:noreply, load_nav_others(socket)}

  def handle_info({:node_services_stopped, node_id}, %{assigns: %{node_id: own}} = socket)
      when node_id != own,
      do: {:noreply, drop_nav_node(socket, node_id)}

  # a client process that restarted announces its node as new
  def handle_info(
        {event, pubsub_topic, %{} = state},
        %{assigns: %{node_id: node_id}} = socket
      )
      when event in [:state_change, :new_node] and node_id != nil do
    if pubsub_topic == Topics.node_address(node_id) do
      {:noreply, own_state_change(socket, state)}
    else
      {:noreply, socket}
    end
  end

  # New system definitions: mount again in place. Until then the pages come from the new code too,
  # as a closure of the old one fails once a second load purges it.
  def handle_info({:system_definitions, _generation}, socket) do
    socket =
      assign(socket, :pages, socket.assigns.match && Systems.view_pages(socket.assigns.match))

    %{address: address, local_name: local_name, wanted_page: page} = socket.assigns

    {:noreply,
     push_navigate(socket,
       to: SystemNav.view_path(address, local_name, Pages.query(page)),
       replace: true
     )}
  end

  def handle_info({:sv_may_send, ref, from}, socket) do
    may_send = if conflict(socket), do: :locked, else: may_send?(socket, ref)
    send(from, {:sv_may_send, ref, may_send})
    {:noreply, socket}
  end

  # from `SystemView.run_command/4`
  def handle_info({:sv_command, role, name, arg, session}, socket)
      when is_binary(role) and is_binary(name) and (is_nil(arg) or is_binary(arg)) do
    {:noreply, run_declared_command(socket, role, name, arg, session)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # makes the `t:Context.module_key/0` of a module name in a session's messages
  defp keys_of(%{assigns: %{distributed?: true}}, {_node_id, uuid}), do: &{uuid, &1}
  defp keys_of(_socket, _session), do: & &1

  defp apply_values(%{assigns: %{sys: sys}} = socket, batch) do
    values_res = apply_batch(sys.values, socket.assigns.index, batch)
    polls_res = apply_poll_intervals(sys.poll_intervals, socket.assigns.poll_index, batch)

    case {values_res, polls_res} do
      {:unchanged, :unchanged} ->
        socket

      _ ->
        sys =
          sys
          |> then(fn s ->
            case values_res do
              {:changed, values} -> %{s | values: values}
              :unchanged -> s
            end
          end)
          |> then(fn s ->
            case polls_res do
              {:changed, polls} -> %{s | poll_intervals: polls}
              :unchanged -> s
            end
          end)

        assign(socket, :sys, sys)
    end
  end

  defp forward_plot_data(%{assigns: %{sys: sys}} = socket, batch) do
    roles = roles_by_module(sys)

    for {module, param, report} <- batch, role <- Map.get(roles, module, []) do
      send_update(SecantServiceWeb.Components.ModulePlot,
        id: Widgets.plot_id(Context.node(sys, role).uuid, role),
        value_update: report,
        parameter: param
      )

      # the trend of the parameter itself, and the dashed line of the value's
      send_update(SecantServiceWeb.Components.Sparkline,
        id: Widgets.sparkline_id(Context.node(sys, role).uuid, role, param),
        append: report,
        series: "value"
      )

      if param == "target" do
        send_update(SecantServiceWeb.Components.Sparkline,
          id: Widgets.sparkline_id(Context.node(sys, role).uuid, role, "value"),
          append: report,
          series: "target"
        )
      end
    end

    forward_activity_status(sys, batch)
    forward_to_xy_plots(socket.assigns.xy_plots, batch)
  end

  defp own_state_change(%{assigns: %{node: node}} = socket, state) when node != nil do
    %{online?: connected} = connection = SystemNav.connection(state, node.uuid)

    socket =
      socket
      |> assign(:nav_own, SystemNav.put_connection(socket.assigns.nav_own, connection))
      |> assign_nav()

    case socket.assigns.sys do
      nil ->
        socket

      sys ->
        socket |> assign(:connected, connected) |> assign(:sys, %{sys | writable?: connected})
    end
  end

  defp own_state_change(socket, _state), do: socket

  defp forward_to_xy_plots(plots, _batch) when map_size(plots) == 0, do: :ok

  defp forward_to_xy_plots(plots, batch) do
    by_param = Enum.group_by(batch, fn {module, param, _} -> {module, param} end, &elem(&1, 2))

    for {id, wants} <- plots do
      reports =
        for {key, want} <- wants,
            reports = by_param |> Map.get(want, []) |> Enum.concat(),
            reports != [],
            into: %{},
            do: {key, reports}

      if reports != %{},
        do: send_update(SecantServiceWeb.Components.XYPlot, id: id, reports: reports)
    end

    :ok
  end

  # for the activity strip of a channel's plot
  defp forward_activity_status(sys, batch) do
    statuses = for {module, "status", reports} <- batch, into: %{}, do: {module, reports}

    if statuses != %{} do
      for {role, _module} <- sys.modules,
          %{controller: controller} <- [Map.get(sys.activity_sources, module_key(sys, role))],
          reports = Map.get(statuses, Context.module_key(sys, role, controller)),
          reports != nil do
        send_update(SecantServiceWeb.Components.ModulePlot,
          id: Widgets.plot_id(Context.node(sys, role).uuid, role),
          activity_status: reports
        )
      end
    end
  end

  defp roles_by_module(sys) do
    Enum.reduce(sys.modules, %{}, fn {role, _module}, acc ->
      Map.update(acc, module_key(sys, role), [role], &[role | &1])
    end)
  end

  @impl true
  def handle_event("sv_validate", %{"value" => raw} = params, socket) when is_binary(raw) do
    with %{sys: sys} when sys != nil <- socket.assigns,
         {:ok, target, _module, _param, info} <- write_target(sys, params) do
      {:noreply, put_draft(socket, target, params["value"], validate(params["value"], info))}
    else
      _ -> {:noreply, socket}
    end
  end

  # only the changed field gets a draft, so that the others keep following the node
  def handle_event("sv_validate", %{"members" => members} = params, socket)
      when is_map(members) do
    with %{sys: sys} when sys != nil <- socket.assigns,
         {:ok, {role, param, path}, _module, _parameter, _info} <- write_target(sys, params),
         {:ok, fields} <- form_fields(sys, role, param, params["path"], members) do
      changed = changed_field(params["_target"])
      socket = put_draft(socket, Widgets.form_target(role, param, path), nil, nil)

      {:noreply,
       Enum.reduce(fields, socket, fn
         {^changed, raw, info} = field, acc ->
           key = Widgets.field_target(role, param, changed)

           if changes?(sys, role, param, field),
             do: put_draft(acc, key, raw, validate(raw, info)),
             else: delete_draft(acc, key)

         _field, acc ->
           acc
       end)}
    else
      _ -> {:noreply, socket}
    end
  end

  # the argument of a command is checked when it is run
  def handle_event("sv_validate", %{"command" => name, "arg" => arg} = params, socket)
      when is_binary(name) and is_binary(arg) do
    with %{"role" => role} when is_binary(role) <- params,
         %{sys: sys} when sys != nil <- socket.assigns,
         true <- session?(sys, role, params["session"]),
         %{} <- Widgets.command(sys, role, name) do
      {:noreply, put_draft(socket, Widgets.command_target(role, name), arg, nil)}
    else
      _ -> {:noreply, socket}
    end
  end

  # Sends only the members that were edited. A select that differs from the member's value without a
  # draft is not an edit: the browser still shows an older value.
  def handle_event("sv_write", %{"members" => members} = params, socket) when is_map(members) do
    sys = socket.assigns.sys

    with true <- sys != nil and Context.online?(sys, params["role"]),
         {:ok, {role, param, path}, module, parameter, _info} <- write_target(sys, params),
         false <- parameter.readonly,
         {:ok, fields} <- form_fields(sys, role, param, params["path"], members) do
      target = Widgets.form_target(role, param, path)
      changes = Enum.filter(fields, &edited?(sys, role, param, &1))

      # a select whose value the node has reached by itself follows the node again
      socket =
        Enum.reduce(fields, socket, fn {member, _raw, info} = field, acc ->
          if select?(info) and not changes?(sys, role, param, field),
            do: delete_draft(acc, Widgets.field_target(role, param, member)),
            else: acc
        end)

      socket =
        Enum.reduce(changes, socket, fn {member, raw, info}, acc ->
          put_draft(acc, Widgets.field_target(role, param, member), raw, validate(raw, info))
        end)

      decoded = for {member, raw, info} <- changes, do: {member, raw, decode(raw, info)}

      cond do
        Enum.any?(decoded, &match?({_, _, {:error, _}}, &1)) ->
          {:noreply, put_draft(socket, target, nil, "Some fields are not valid")}

        decoded == [] ->
          {:noreply, put_draft(socket, target, nil, "Nothing to set")}

        true ->
          values = for {member, _raw, {:ok, value}} <- decoded, do: {member, value}
          sent = for {member, raw, _} <- decoded, do: {member, raw}

          {:noreply,
           socket
           |> put_draft(target, nil, nil)
           |> start_change(target, module, parameter, sent, fn read ->
             NodeControl.members_payload(parameter.datainfo, values, read)
           end)}
      end
    else
      _ ->
        Logger.debug(
          "system view: form write refused: #{inspect(Map.take(params, ~w(role param path)))}"
        )

        {:noreply, socket}
    end
  end

  # the browser sends no fields of a form whose fields are all disabled
  def handle_event("sv_write", %{"role" => _, "param" => _} = params, socket)
      when not is_map_key(params, "value") and not is_map_key(params, "members"),
      do: handle_event("sv_write", Map.put(params, "members", %{}), socket)

  def handle_event("sv_write", %{"value" => raw} = params, socket) when is_binary(raw) do
    sys = socket.assigns.sys

    with true <- sys != nil and Context.online?(sys, params["role"]),
         {:ok, target, module, parameter, info} <- write_target(sys, params),
         false <- parameter.readonly do
      {_role, _param, path} = target

      case decode(raw, info) do
        {:ok, value} ->
          {:noreply,
           socket
           |> put_draft(target, raw, nil)
           |> start_change(target, module, parameter, raw, fn read ->
             NodeControl.member_payload(parameter.datainfo, blank_to_nil(path), value, read)
           end)}

        {:error, message} ->
          {:noreply, put_draft(socket, target, raw, message)}
      end
    else
      _ ->
        Logger.debug(
          "system view: write refused: #{inspect(Map.take(params, ~w(role param path)))}"
        )

        {:noreply, socket}
    end
  end

  def handle_event("sv_command", %{"role" => role, "command" => name} = params, socket)
      when is_binary(role) and is_binary(name) and
             (not is_map_key(params, "arg") or is_binary(:erlang.map_get("arg", params))) do
    {:noreply, run_declared_command(socket, role, name, params["arg"], params["session"])}
  end

  # malformed or forged
  def handle_event(event, params, socket) do
    Logger.debug("system view: ignored #{inspect(event)} #{inspect(params, limit: 5)}")
    {:noreply, socket}
  end

  # `arg` is JSON text or nil
  defp run_declared_command(socket, role, name, arg, session) do
    sys = socket.assigns.sys

    with true <- sys != nil and Context.online?(sys, role),
         true <- session?(sys, role, session) or (name == "stop" and session == nil),
         %{} = command <- Widgets.command(sys, role, name),
         %{} = module <- Map.get(sys.modules, role) do
      target = Widgets.command_target(role, name)

      case NodeControl.command_payload(%{"argument" => command.argument}, arg) do
        {:ok, json} ->
          socket = put_draft(socket, target, arg, nil)
          {node, node_id} = node_of(socket, role)
          key = {:cmd, to_string(node.host), to_string(node.port), module.name, name}

          start_write(
            socket,
            target,
            key,
            &run_command(&1, &2, node_id, node.uuid, module, name, json)
          )

        {:error, message} ->
          put_draft(socket, target, arg, message)
      end
    else
      _ ->
        Logger.debug("system view: command refused: #{inspect(%{role: role, command: name})}")
        socket
    end
  end

  defp node_of(socket, role) do
    node = Context.node(socket.assigns.sys, role)
    {node, Map.get(node, :node_id, socket.assigns.node_id)}
  end

  # Whether an event is meant for the node that is now in `role`: the browser may have sent it
  # before it showed another one. Only the page of a single node takes events without a session.
  defp session?(sys, _role, nil), do: sys.nodes == %{}
  defp session?(sys, role, session), do: session == Context.session(sys, role)

  # `{:ok, target, module, parameter, member_datainfo}` or :error
  defp write_target(sys, %{"role" => role, "param" => param} = params)
       when is_binary(role) and is_binary(param) do
    path = params["path"]

    with true <- is_nil(path) or is_binary(path),
         path = blank_to_nil(path),
         true <- session?(sys, role, params["session"]),
         true <- param in Map.get(sys.reads, role, []),
         %{} = module <- Map.get(sys.modules, role),
         %{datainfo: datainfo} = parameter <- Widgets.parameter(sys, role, param),
         {:ok, info} <- ValuePath.info(datainfo, path) do
      {:ok, Widgets.target(role, param, path), module, parameter, info}
    else
      _ -> :error
    end
  end

  defp write_target(_sys, _params), do: :error

  # `{:ok, [{path, raw, member_datainfo}]}` of the members under the form's `path`, or :error
  defp form_fields(sys, role, param, form_path, members) do
    prefix = blank_to_nil(form_path)

    # LiveView marks the fields not yet touched with `_unused_<name>` keys
    members =
      Map.reject(members, fn {key, _} ->
        is_binary(key) and String.starts_with?(key, "_unused_")
      end)

    case Widgets.parameter(sys, role, param) do
      %{datainfo: datainfo} ->
        Enum.reduce_while(members, {:ok, []}, fn
          {path, raw}, {:ok, acc} when is_binary(path) and path != "" and is_binary(raw) ->
            with true <- under?(path, prefix),
                 {:ok, info} <- ValuePath.info(datainfo, path) do
              {:cont, {:ok, [{path, raw, info} | acc]}}
            else
              _ -> {:halt, :error}
            end

          _field, _acc ->
            {:halt, :error}
        end)

      _ ->
        :error
    end
  end

  # `_target` of a form's change event
  defp changed_field(["members", path]) when is_binary(path), do: path
  defp changed_field(_target), do: nil

  # text typed, or a select moved off the member's current value
  defp changes?(_sys, _role, _param, {_member, "", _info}), do: false

  defp changes?(sys, role, param, {member, raw, %{"type" => type}}) when type in ~w(enum bool) do
    case Widgets.lookup(sys, role, param, member) do
      {:ok, current, _info} -> raw != Jason.encode!(current)
      _ -> true
    end
  end

  defp changes?(_sys, _role, _param, _field), do: true

  defp select?(%{"type" => type}), do: type in ~w(enum bool)
  defp select?(_info), do: false

  defp edited?(sys, role, param, {member, raw, %{"type" => type}} = field)
       when type in ~w(enum bool) do
    match?(%{text: ^raw}, Map.get(sys.drafts, Widgets.field_target(role, param, member))) and
      changes?(sys, role, param, field)
  end

  defp edited?(sys, role, param, field), do: changes?(sys, role, param, field)

  defp delete_draft(socket, key) do
    sys = socket.assigns.sys
    assign(socket, :sys, %{sys | drafts: Map.delete(sys.drafts, key)})
  end

  # Keeps what a write sent, if it was started: the text of a value, or `[{member, text}]` of a form.
  defp remember_sent(socket, target, before, sent) do
    case Map.get(socket.assigns.sys.writes, target) do
      {:pending, _} = pending when pending != before ->
        assign(socket, :sent, Map.put(socket.assigns.sent, target, sent))

      _ ->
        socket
    end
  end

  # the fields of an accepted write follow the node again, unless they were edited since it was sent
  defp settle_sent(socket, target, state) do
    {sent, rest} = Map.pop(socket.assigns.sent, target)
    socket = assign(socket, :sent, rest)
    sys = writing(socket)

    if match?({:ok, _}, state) and sys != nil and sent != nil do
      drafts =
        target
        |> sent_drafts(sent)
        |> Enum.reduce(sys.drafts, fn {key, raw}, drafts ->
          case drafts do
            %{^key => %{text: ^raw}} -> Map.delete(drafts, key)
            _ -> drafts
          end
        end)

      put_writing(socket, %{sys | drafts: drafts})
    else
      socket
    end
  end

  defp sent_drafts({:form, role, param, _path}, sent),
    do: for({member, raw} <- sent, do: {Widgets.field_target(role, param, member), raw})

  defp sent_drafts(target, raw), do: [{target, raw}]

  defp under?(_path, nil), do: true
  defp under?(path, prefix), do: String.starts_with?(path, prefix <> ".")

  defp blank_to_nil(path) when path in [nil, ""], do: nil
  defp blank_to_nil(path) when is_binary(path), do: path

  defp decode(raw, info) do
    with {:ok, value} <- NodeControl.decode_input(raw, info),
         {:ok, _} <- NodeControl.validate_against_datainfo(info, value) do
      {:ok, value}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _ -> {:error, "Not a valid #{ValueFormat.type_label(info)}"}
    end
  end

  defp validate(raw, info) do
    if raw in [nil, ""] do
      nil
    else
      case decode(raw, info) do
        {:ok, _} -> nil
        {:error, message} -> message
      end
    end
  end

  defp put_draft(socket, target, text, error) do
    sys = socket.assigns.sys

    assign(socket, :sys, %{sys | drafts: Map.put(sys.drafts, target, %{text: text, error: error})})
  end

  @locked "Not sent: locked while the system's nodes are in conflict"

  @not_sent %{
    unknown_current: "Not sent: the current value is unknown",
    not_connected: "Not sent: node not connected",
    uninitialized: "Not sent: node not connected",
    locked: @locked,
    expired: "Not sent: timed out"
  }

  # `sent` as for `remember_sent/4`, `payload` as for `write/7`
  defp start_change(socket, target, module, parameter, sent, payload) do
    {node, node_id} = node_of(socket, target_role(target))
    key = {:set, to_string(node.host), to_string(node.port), module.name, parameter.name}
    before = Map.get(socket.assigns.sys.writes, target)

    socket
    |> start_write(target, key, &write(&1, &2, node_id, node.uuid, module, parameter, payload))
    |> remember_sent(target, before, sent)
  end

  defp start_write(socket, target, {:cmd, _, _, _, "stop"} = key, job),
    do: send_write(socket, target, key, job)

  defp start_write(socket, target, key, job) do
    cond do
      match?({:pending, _}, Map.get(socket.assigns.sys.writes, target)) ->
        socket

      conflict(socket) != nil ->
        put_write(socket, target, {:error, @locked})

      true ->
        send_write(socket, target, key, job)
    end
  end

  defp send_write(socket, target, key, job) do
    ref = make_ref()
    page = self()
    done = &settle(&1, target, ref, &2)

    case NodeOperations.start(socket, key, fn -> job.(page, ref) end, done) do
      {:ok, socket} ->
        put_write(socket, target, {:pending, ref})

      :busy ->
        put_write(socket, target, {:error, "Another change of this is still being sent"})
    end
  end

  # only for the pending write: an earlier one may be of a session whose parameter had another type
  defp settle(socket, target, ref, result) do
    if pending?(socket, target, ref) do
      state = feedback(target, result, writing(socket))
      socket |> put_write(target, state) |> settle_sent(target, state)
    else
      socket
    end
  end

  # not when the node of the write `ref` has left the system on screen
  defp may_send?(socket, ref) do
    sys = writing(socket)

    sys != nil and
      Enum.any?(sys.writes, fn {target, state} ->
        state == {:pending, ref} and contributes?(socket, sys, target_role(target))
      end)
  end

  defp contributes?(%{assigns: %{distributed?: false}}, _sys, _role), do: true

  defp contributes?(socket, sys, role) do
    %{node_id: node_id, uuid: uuid} = Context.node(sys, role)
    socket.assigns.sessions[node_id] == uuid
  end

  defp pending?(socket, target, ref) do
    sys = writing(socket)
    sys != nil and Map.get(sys.writes, target) == {:pending, ref}
  end

  defp put_write(socket, target, state) do
    sys = writing(socket)
    put_writing(socket, %{sys | writes: Map.put(sys.writes, target, state)})
  end

  @doc false
  # Runs in the write task. `payload` makes the whole value to send from a function that reads the
  # current one, as SECoP has no change of a single member.
  def write(page, ref, node_id, uuid, module, parameter, payload) do
    read = fn -> reader().(node_id, module.name, parameter.name) end

    with :ok <- session(node_id, uuid),
         {:ok, value} <- payload.(read),
         :ok <- owns(page, ref),
         # again, as reading the value and asking the page take time
         :ok <- session(node_id, uuid) do
      NodeStatem.change(node_id, module.name, parameter.name, Jason.encode!(value))
    end
  end

  @doc false
  # runs in the write task
  def run_command(page, ref, node_id, uuid, module, command, json) do
    # `stop` is never locked
    with :ok <- if(command == "stop", do: :ok, else: owns(page, ref)),
         :ok <- session(node_id, uuid) do
      NodeStatem.execute_command(node_id, module.name, command, json)
    end
  end

  defp session(node_id, uuid),
    do: if(NodeControl.session_ok?(node_id, uuid), do: :ok, else: {:error, :not_connected})

  defp owns(page, ref) do
    send(page, {:sv_may_send, ref, self()})

    receive do
      {:sv_may_send, ^ref, true} -> :ok
      {:sv_may_send, ^ref, false} -> {:error, :expired}
      {:sv_may_send, ^ref, :locked} -> {:error, :locked}
    after
      1_000 -> {:error, :expired}
    end
  end

  defp feedback(target, result, sys) do
    case result do
      {:changed, _module, _parameter, [value, _qualifiers]} ->
        {:ok, "Accepted: " <> accepted_text(target, value, sys)}

      {:done, _module, _command, _report} ->
        {:ok, "Done"}

      {:error, _type, _specifier, error_class, error_message, _} ->
        {:error,
         "Rejected by node: " <>
           Widgets.node_text(error_class) <> " " <> Widgets.node_text(error_message)}

      {:error, {:invalid_current, message}} ->
        {:error, "Not sent: the current value is invalid (#{message})"}

      {:error, {:invalid, message}} ->
        {:error, message}

      # the connection dropped or the node process ended while the request waited: it may have
      # been sent
      {:error, reason} when reason in [:disconnected, :not_found] ->
        {:error, "Connection lost — the value may or may not have been applied"}

      {:error, reason} when is_map_key(@not_sent, reason) ->
        {:error, @not_sent[reason]}

      other ->
        Logger.error("system view: write failed: #{inspect(other)}")
        {:error, "No answer from node — the value may or may not have been applied"}
    end
  end

  defp accepted_text({role, param, path}, value, sys) when is_binary(param) do
    case Widgets.parameter(sys, role, param) do
      %{datainfo: datainfo} ->
        case ValuePath.get(value, datainfo, blank_to_nil(path)) do
          {:ok, member, info} -> Widgets.format(member, info)
          :error -> Widgets.format(value, datainfo)
        end

      _ ->
        "ok"
    end
  end

  defp accepted_text({:form, role, param, path}, value, sys),
    do: accepted_text({role, param, path}, value, sys)

  defp accepted_text(_target, _value, _sys), do: "ok"

  defp node_name(node, address),
    do:
      SecantService.NodeGroups.display_name(%{equipment_id: node.equipment_id, address: address})

  defp reader,
    do: Application.get_env(:secant_service, :system_view_reader, &NodeControl.read_current/3)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:systems}>
      <div class="sv-page" id="system-view">
        <Nav.system_rail
          tabs={@nav}
          current={@nav_current && @nav_current.key}
          address={@nav_address}
        />
        <div :if={@status == :ok and @pages} class="sv-column">
          <header
            id="system-header"
            phx-hook="ViewBars"
            class="sticky top-[var(--app-bar-h,0px)] z-20 flex flex-col gap-1.5 sc-panel sc-panel-soft px-3 py-1.5 shadow-sm"
          >
            <div class="flex flex-wrap items-center gap-x-3 gap-y-1 xl:flex-nowrap">
              <.link
                id="back-to-systems"
                navigate={~p"/systems"}
                class="btn btn-xs btn-ghost btn-square -mx-1 max-md:hidden"
                title="All systems"
                aria-label="All systems"
              >
                <.icon name="hero-arrow-left-micro" class="size-4" />
              </.link>
              <Nav.rail_button tabs={@nav} />
              <h1
                class="min-w-24 truncate text-lg leading-tight font-bold"
                title={@match.local_name}
              >
                <.tech_name name={@match.local_name} />
              </h1>
              <span
                class="sc-adv min-w-0 truncate rounded bg-base-300 px-1.5 py-0.5 font-mono text-xs"
                title={"#{@match.system}:#{@match.version}"}
              >
                {@match.system}:{@match.version}
              </span>
              <Nav.subsystem_menu
                entry={@nav_current}
                local_name={@local_name}
                nodes={
                  if(@distributed?, do: nodes(@distributed, DistributedSystems.root(@local_name)))
                }
              />
              <.header_description text={@match.description} />
              <.link
                :if={@assembled}
                id="open-assembled"
                navigate={assembled_path(@assembled, @wanted_page)}
                class="btn btn-xs btn-primary btn-outline shrink-0"
                title="Other nodes provide parts of this system: open it with all of them"
              >
                <.system_icon nodes={nodes(@distributed, DistributedSystems.root(@assembled))} />
                All nodes of {DistributedSystems.root(@assembled)}
              </.link>
              <%!-- several nodes can have a system of this name --%>
              <span
                :if={!@distributed?}
                id="system-node"
                class="sc-plain sc-chip min-w-0 truncate"
                title="The node this system is on"
              >
                {node_name(@node, @address)}{if @namesakes?, do: " · #{@address}"}
              </span>
              <span
                :if={!@distributed?}
                class="sc-adv min-w-0 truncate font-mono text-xs text-muted"
                title={"#{@node.equipment_id} · #{@address}"}
              >
                {@node.equipment_id} · {@address}
              </span>
              <span
                id="system-connection"
                data-connected={to_string(@connected)}
                class={[
                  "sc-status shrink-0",
                  if(@connected, do: "text-st-idle", else: "text-muted")
                ]}
              >
                <span class={[
                  "size-2 rounded-full",
                  if(@connected, do: "bg-st-idle-fill", else: "bg-st-off")
                ]}></span>
                {connection_text(@connected, @sys)}
              </span>
              <%!-- every module, not only the view's --%>
              <.link
                :if={!@distributed?}
                id="open-dashboard"
                navigate={~p"/dashboard?#{%{node: @address}}"}
                class="btn btn-xs btn-ghost shrink-0"
              >
                <.icon name="hero-chart-bar-square-micro" class="size-4" /> Dashboard
              </.link>
              <.link
                :if={path = history_path(assigns)}
                id="open-history"
                navigate={path}
                class="btn btn-xs btn-ghost shrink-0"
              >
                <.icon name="hero-clock-micro" class="size-4" /> History
              </.link>
              <.screen_buttons />
            </div>
            <%!-- only there when one of them has something to say --%>
            <div class="hidden flex-wrap items-center gap-x-3 gap-y-1 has-[*]:flex">
              <.page_tabs
                pages={@pages}
                sys={@sys}
                wanted={@wanted_page}
                base={SystemNav.view_path(@address, @local_name)}
              />
              <Nav.missing_parts sys={@sys} />
              <Nav.contributors :if={@listed} listed={@listed} />
              <Nav.conflict :if={@conflict} conflict={@conflict} root={conflict_root(assigns)} />
            </div>
          </header>
          <.view_pages pages={@pages} sys={@sys} wanted={@wanted_page} />
        </div>
        <div :if={!(@status == :ok and @pages)} class="sv-column">
          <div class="md:hidden"><Nav.rail_button tabs={@nav} /></div>
          <div
            id="system-unavailable"
            class="mx-auto mt-16 max-w-xl sc-panel p-6 text-center"
          >
            <Nav.conflict :if={@conflict} conflict={@conflict} root={conflict_root(assigns)} />
            <p class="font-semibold">{unavailable_title(@status, @local_name, @distributed?)}</p>
            <%= if @status == :no_view and @lacking do %>
              <Nav.lacking
                lacking={@lacking}
                left={left_roles(@listed, @local_name)}
                nobody={
                  if(@distributed?,
                    do: "which no connected node provides",
                    else: "which the node does not provide"
                  )
                }
              />
              <p class="mt-2 text-sm text-muted">It opens by itself once they are there.</p>
            <% else %>
              <p class="mt-1 text-sm text-muted">{unavailable_text(@status, @distributed?)}</p>
            <% end %>
            <Nav.problems :if={@status == :invalid and !@conflict} problems={@listed.problems} />
            <div :if={@listed} class="mt-3 flex justify-center">
              <Nav.contributors listed={@listed} />
            </div>
            <.link navigate={~p"/systems"} class="btn btn-sm btn-ghost mt-3">All systems</.link>
            <.link
              :if={path = @distributed? && history_path(assigns)}
              id="open-history"
              navigate={path}
              class="btn btn-sm btn-ghost mt-3"
            >
              <.icon name="hero-clock-micro" class="size-4" /> History
            </.link>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end

  # only the recorded sessions of a remembered distributed system can be found
  defp history_path(%{distributed?: true, listed: listed, local_name: path, wanted_page: page}),
    do: if(listed && listed.known?, do: SystemNav.history_path(path, Pages.query(page)))

  defp history_path(%{node: node, match: match, wanted_page: page}),
    do: ~p"/browse/node/#{node.uuid}/systems/#{match.local_name}?#{Pages.query(page)}"

  defp conflict_root(%{distributed?: true, local_name: path}), do: DistributedSystems.root(path)

  defp conflict_root(%{distributed: distributed, conflict: conflict}),
    do: Enum.find_value(distributed, &(&1.conflict == conflict && &1.root))

  defp connection_text(true, _sys), do: "Live"
  defp connection_text(false, %{writable?: true}), do: "Partly connected"
  defp connection_text(false, _sys), do: "Disconnected"

  # the roles below `path` that went with a node, `%{role_path => node}`
  defp left_roles(nil, _path), do: %{}

  defp left_roles(listed, path) do
    for {role_path, node} <- listed.left,
        String.starts_with?(role_path, path <> "."),
        into: %{},
        do: {String.replace_prefix(role_path, path <> ".", ""), node}
  end

  defp unavailable_title(:starting, _name, _distributed?), do: "The node is starting"
  defp unavailable_title(:unknown_node, name, true), do: "There is no distributed system #{name}"

  defp unavailable_title(:off, name, _distributed?),
    do: "No node of #{DistributedSystems.root(name)} is running"

  defp unavailable_title(:unknown_node, _name, _distributed?), do: "Node not connected"

  defp unavailable_title(:invalid, name, _distributed?),
    do: "The nodes' parts of #{DistributedSystems.root(name)} do not fit together"

  defp unavailable_title(_status, name, _distributed?), do: "No view for #{name}"

  defp unavailable_text(:starting, _), do: "The view opens once the node's services are ready."

  defp unavailable_text(:unknown_node, true),
    do:
      "Two connected nodes have to declare parts of it. If one does, it is listed with that node."

  defp unavailable_text(:off, _), do: "The view opens by itself once enough of them are back."

  defp unavailable_text(:unknown_node, _), do: "No connected node has this address."
  defp unavailable_text(:invalid, _), do: "Each node's own part is listed with the node."

  defp unavailable_text(_status, true),
    do: "The nodes do not declare this system, or no system definition gives it a view."

  defp unavailable_text(_status, _),
    do: "The node does not declare this system, or no system definition gives it a view."
end
