defmodule SecantServiceWeb.DistributedSystems do
  @moduledoc """
  The systems spread over several of the running nodes (draft RFC-110),
  assembled by `SecantService.Systems.Distributed` and matched to views.

  One process holds the description of every node with running services and
  assembles them again when services start or stop, a node connects or
  disconnects, or the system definitions load. Pages read the result from
  ETS: `list/0` for the Systems page and the tabs, `fetch/1` for the live
  view of one system. A change is broadcast as `:distributed_systems` on
  `SecantService.Topics.distributed_systems/0`.

  A system is *distributed* once two nodes have contributed to it. It stays
  so when nodes leave, and lists them as `missing`, until this process
  restarts or the node comes back without the system: a node that is away
  cannot be told from one that was never there in any other way. With all
  its nodes gone it is no longer listed.

  Roots whose names differ only in case are listed too, as invalid: most
  likely they were meant to be one system.

  An invalid assembly (`problems`) gets no view, and its nodes' own parts
  stay listed as systems of those nodes. The parts of a valid one are
  `hidden/1` there: they show up in the assembled system.
  """
  use GenServer

  require Logger

  alias SecantService.Acquisition
  alias SecantService.NodeControl
  alias SecantService.NodeSupervisor
  alias SecantService.NodeValues
  alias SecantService.Systems.Distributed
  alias SecantService.Topics
  alias SecantServiceWeb.ClientSubscription
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems

  @table __MODULE__
  @address "distributed"
  @client_state_timeout_ms 500
  @retry_ms 1_000

  @typedoc """
  A distributed system as listed: `rows` as `SystemNav.rows/2`, and `entry`
  its tab (`SystemNav.node_entries/4`), nil without a view. `left` leads from
  the paths of the module roles that went with a missing node to that node.
  """
  @type listed :: %{
          root: String.t(),
          reference: String.t(),
          description: String.t() | nil,
          contributors: [map()],
          missing: [String.t()],
          left: %{String.t() => String.t()},
          problems: [String.t()],
          rows: [map()],
          entry: map() | nil
        }

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  What stands for the node address in the path and keys of a distributed
  system. No node has this address: it has no port.
  """
  def address, do: @address

  @doc "The distributed systems, valid or not, by root name."
  @spec list() :: [listed()]
  def list do
    case lookup(:list) do
      {:ok, list} -> list
      :error -> []
    end
  end

  @doc "The assembly of the distributed system `root`, with its `list/0` entry."
  @spec fetch(String.t()) :: {:ok, listed(), Distributed.t()} | :error
  def fetch(root) do
    case lookup({:assembly, root}) do
      {:ok, {listed, assembly}} -> {:ok, listed, assembly}
      :error -> :error
    end
  end

  defp lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, value}] -> {:ok, value}
      [] -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @doc ~s|The root of a system's path: `"hotel.slot1"` → `"hotel"`.|
  def root(path), do: path |> String.split(".", parts: 2) |> hd()

  @doc """
  The top-level systems of nodes that are parts of a valid distributed
  system in `list`, as a set of `{address, local_name}`.
  """
  def hidden(list) do
    for %{problems: []} = listed <- list,
        contributor <- listed.contributors,
        into: MapSet.new(),
        do: {contributor.address, listed.root}
  end

  @doc "The names of the top-level systems of the node at `address` in `hidden/1`."
  def parts(list, address),
    do: for({^address, name} <- hidden(list), do: name) |> Enum.sort()

  @doc """
  The systems of `node` at `address` that are only there as part of a valid
  distributed system in `list`: its parts, and the subsystems that no other
  top-level system of the node contains, `%{local_name => path}` with their
  path in the assembled system.
  """
  def assembled(list, address, node) do
    case parts(list, address) do
      [] ->
        %{}

      parts ->
        rows = SystemNav.rows(node, %{}, parts)

        rows
        |> Enum.filter(&(&1.ancestors == [] and &1.local_name in parts))
        |> Enum.flat_map(&part_paths(node, &1.local_name))
        # the first path of a name counts
        |> Enum.reverse()
        |> Map.new()
        |> Map.drop(own(rows, parts))
    end
  end

  # `{local_name, path}` of a part and its subsystems, the shortest paths first
  defp part_paths(node, part) do
    subsystems =
      node
      |> SecantService.Systems.subsystem_paths(part)
      |> Enum.sort_by(fn {path, _name} -> {length(String.split(path, ".")), path} end)
      |> Enum.map(fn {path, name} -> {name, part <> "." <> path} end)

    [{part, part} | subsystems]
  end

  # the systems counted under a top-level system of the node's own
  defp own(rows, parts) do
    for row <- rows,
        (List.first(row.ancestors) || row.local_name) not in parts,
        do: row.local_name
  end

  @doc "Whether every node of a listed system is there and connected."
  def complete?(listed),
    do: listed.missing == [] and Enum.all?(listed.contributors, & &1.connected?)

  @doc """
  The view match of the system at `path` in an assembly, as
  `SecantServiceWeb.Systems.view/2` gives it, or nil. Its modules are those
  of the nodes, under their own names, and `nodes` has the node of each role.
  In `absent`, a role that went with one of the nodes in `left` (of
  `t:listed/0`) is `{:left, equipment_id}`. `sources` are the acquisition and
  activity sources of its nodes' modules, by `{uuid, module}`.
  """
  def view(assembly, path, left \\ %{})

  def view(%{problems: []} = assembly, path, left) do
    with %{} = match <- Systems.view(assembly.node, path) do
      contributors = Map.new(assembly.contributors, &{&1.node_id, &1})
      found = Map.new(match.modules, fn {role, m} -> {role, assembly.modules[m.name]} end)

      match
      |> Map.put(:modules, Map.new(found, fn {role, {_id, module}} -> {role, module} end))
      |> Map.update!(:absent, &absences(&1, path, left))
      |> Map.put(:sources, Map.get(assembly, :sources, %{acquisition: %{}, activity: %{}}))
      |> Map.put(
        :nodes,
        Map.new(found, fn {role, {id, _}} -> {role, role_node(contributors[id])} end)
      )
    end
  end

  def view(_assembly, _path, _left), do: nil

  # the absent roles of the system at `path`, with the node that took each away
  defp absences(absent, path, left) do
    Map.new(absent, fn {role, level} ->
      case Map.fetch(left, path <> "." <> role) do
        {:ok, equipment_id} -> {role, {:left, equipment_id}}
        :error -> {role, level}
      end
    end)
  end

  defp role_node(%{node_id: {host, port}} = contributor) do
    contributor
    |> Map.take([:node_id, :uuid, :equipment_id])
    |> Map.merge(%{host: to_string(host), port: port})
  end

  ## Server

  @impl true
  def init(_opts) do
    # the subscription links to the client's PubSub, which restarts with the
    # node runtime: monitored and subscribed again instead
    Process.flag(:trap_exit, true)
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    :ets.insert(@table, {:list, []})

    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())

    # nodes: %{node_id => {description, connected?}}; seen: %{root =>
    # %{equipment_id => paths of the module roles it provided}}; client: the newest state heard
    # of each node that is being read; sources: %{uuid => what its plots need}
    state = %{sources: %{}, nodes: %{}, seen: %{}, reads: %{}, client: %{}, pubsub_ref: nil}
    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state) do
    # after a crash the pages still show what the process before had found
    broadcast()
    {:noreply, state |> subscribe() |> read_all()}
  end

  @impl true
  def handle_info({:node_services_ready, node_id, _uuid}, state),
    do: {:noreply, read(state, node_id)}

  def handle_info({:node_services_stopped, node_id}, state),
    do: {:noreply, state |> drop(node_id) |> publish()}

  def handle_info({:system_definitions, _generation}, state), do: {:noreply, publish(state)}

  def handle_info({:state_change, address, client_state}, state) do
    case Topics.parse_node_address(address) do
      {:ok, node_id} ->
        {:noreply, state |> hear(node_id, client_state) |> put_connected(node_id, client_state)}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info({:read, node_id}, state), do: {:noreply, read(state, node_id)}

  # the PubSub is back: what it sent meanwhile is lost
  def handle_info(:subscribe_client_pubsub, state) do
    state = subscribe(state)
    {:noreply, if(state.pubsub_ref, do: read_all(state), else: state)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{pubsub_ref: ref} = state) do
    {:noreply, %{state | pubsub_ref: ClientSubscription.retry(), client: %{}}}
  end

  # a read ended without a result
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) when is_map_key(state.reads, ref),
    do: {:noreply, finish_read(state, ref, :error)}

  def handle_info({ref, result}, state) when is_map_key(state.reads, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_read(state, ref, result)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp subscribe(state),
    do: %{state | pubsub_ref: ClientSubscription.subscribe("state_change")}

  ## Reading descriptions, each in its own task: a slow node delays no other

  defp read_all(state) do
    running = running()

    state
    |> then(&Enum.reduce(Map.keys(&1.nodes) -- running, &1, fn id, acc -> drop(acc, id) end))
    |> then(&Enum.reduce(running, &1, fn id, acc -> read(acc, id) end))
    |> publish()
  end

  defp running do
    NodeSupervisor.list_node_id_services()
  rescue
    ArgumentError -> []
  end

  defp running_uuid(node_id) do
    NodeSupervisor.running_uuid(node_id)
  rescue
    ArgumentError -> nil
  end

  defp read(state, node_id) do
    task =
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
        with {:ok, node} <- NodeValues.get_node_db(node_id),
             do: {:ok, trim(node), sources(node), client_state(node_id)}
      end)

    # only the latest read of a node counts, and what was heard before it is
    # older than what it will find
    {earlier, reads} = Map.split_with(state.reads, fn {_ref, id} -> id == node_id end)
    for {ref, _} <- earlier, do: Process.demonitor(ref, [:flush])

    %{
      state
      | reads: Map.put(reads, task.ref, node_id),
        client: Map.delete(state.client, node_id)
    }
  end

  # Of all its modules, also those that are in no system. A node that breaks
  # this has no such plots, and is assembled all the same.
  defp sources(node) do
    keyed = fn sources -> Map.new(sources, fn {name, s} -> {{node.uuid, name}, s} end) end

    %{
      acquisition: keyed.(Acquisition.sources_by_module(node.modules)),
      activity: keyed.(Acquisition.activity_sources(node.modules))
    }
  rescue
    error ->
      Logger.warning("acquisition sources of #{node.uuid}: #{Exception.message(error)}")
      %{acquisition: %{}, activity: %{}}
  end

  defp hear(state, node_id, client_state) do
    if node_id in Map.values(state.reads),
      do: put_in(state.client[node_id], Map.take(client_state, [:state, :uuid])),
      else: state
  end

  defp client_state(node_id) do
    case NodeControl.client_state(node_id, @client_state_timeout_ms) do
      {:ok, state} -> Map.take(state, [:state, :uuid])
      :error -> nil
    end
  end

  # Drop the large blobs no system needs
  defp trim(node) do
    %{
      node
      | describe_message: nil,
        describe_message_raw: nil,
        ophyd_class: nil,
        check_result: nil
    }
  end

  defp finish_read(state, ref, result) do
    {node_id, reads} = Map.pop(state.reads, ref)
    {heard, client} = Map.pop(state.client, node_id)
    state = %{state | reads: reads, client: client}
    running = running_uuid(node_id)

    case result do
      {:ok, %{uuid: uuid} = node, sources, client_state} when uuid == running ->
        # a change of this session heard since the read began is newer; a new
        # description gives a new session without a change of state
        client_state = if match?(%{uuid: ^uuid}, heard), do: heard, else: client_state
        # its client was busy, and may be connected without another change of state
        if client_state == nil, do: read_later(state, node_id)
        state = put_in(state.sources[uuid], sources)
        state |> put_node(node_id, node, initialized?(client_state, uuid)) |> publish()

      # stopped, or another session, whose own start is read; else busy
      _ ->
        if running != nil, do: read_later(state, node_id)
        state
    end
  end

  defp read_later(state, node_id) do
    if node_id not in Map.values(state.reads),
      do: Process.send_after(self(), {:read, node_id}, @retry_ms)
  end

  defp put_node(state, node_id, node, connected?),
    do: put_in(state.nodes[node_id], {node, connected?})

  defp put_connected(state, node_id, client_state) do
    with {node, was} <- state.nodes[node_id],
         true <- initialized?(client_state, node.uuid) != was do
      state |> put_node(node_id, node, not was) |> publish()
    else
      _ -> state
    end
  end

  defp drop(state, node_id), do: %{state | nodes: Map.delete(state.nodes, node_id)}

  defp initialized?(%{state: :initialized, uuid: uuid}, uuid), do: true
  defp initialized?(_client_state, _uuid), do: false

  ## Assembling

  defp publish(state) do
    state = drop_dead(state)
    nodes = for {id, {node, _}} <- state.nodes, do: {id, node}
    disconnected = for {id, {_, false}} <- state.nodes, do: id
    assemblies = Distributed.assemble(nodes, disconnected)
    seen = seen(state, assemblies)

    distributed =
      Enum.filter(assemblies, fn assembly ->
        length(assembly.contributors) > 1 or is_map_key(seen, assembly.root) or
          assembly.similar != []
      end)
      |> Enum.map(&Map.put(&1, :sources, sources_of(&1, state)))

    list = Enum.map(distributed, &listed(&1, state, seen))
    before = list()

    # the assemblies before the list that leads to them, each with its entry:
    # a page must not see one of them older than the other
    :ets.insert(
      @table,
      Enum.zip_with(distributed, list, &{{:assembly, &1.root}, {&2, &1}})
    )

    :ets.insert(@table, {:list, list})
    roots = Enum.map(list, & &1.root)
    for %{root: root} <- before, root not in roots, do: :ets.delete(@table, {:assembly, root})

    if list != before, do: broadcast()

    %{state | seen: seen}
  end

  defp broadcast do
    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      Topics.distributed_systems(),
      :distributed_systems
    )
  end

  defp sources_of(assembly, state) do
    for %{uuid: uuid} <- assembly.contributors, reduce: %{acquisition: %{}, activity: %{}} do
      acc -> Map.merge(acc, state.sources[uuid], fn _kind, a, b -> Map.merge(a, b) end)
    end
  end

  # Services can end without a `:node_services_stopped`, when the NodeManager
  # is down as well
  defp drop_dead(state) do
    nodes = Map.filter(state.nodes, fn {id, {node, _}} -> running_uuid(id) == node.uuid end)
    uuids = for {_id, {node, _}} <- nodes, do: node.uuid
    %{state | nodes: nodes, sources: Map.take(state.sources, uuids)}
  end

  # What each node contributed to each distributed system so far, without the
  # nodes that are running and no longer do.
  defp seen(state, assemblies) do
    # a node can run at two addresses
    running =
      for {id, {node, _}} <- state.nodes,
          uniq: true,
          do: node.equipment_id || Topics.node_address(id)

    now = Map.new(assemblies, &{&1.root, provided(&1)})
    valid = for %{problems: [], root: root} <- assemblies, into: %{}, do: {root, now[root]}

    state.seen
    |> Map.new(fn {root, nodes} -> {root, Map.drop(nodes, running -- now_ids(now, root))} end)
    |> Map.merge(valid, fn _root, before, now -> Map.merge(before, now) end)
    |> Map.filter(fn {_root, nodes} -> map_size(nodes) > 1 end)
  end

  defp now_ids(now, root), do: now |> Map.get(root, %{}) |> Map.keys()

  # the paths of the module roles each contributor provides
  defp provided(assembly) do
    paths = Enum.group_by(assembly.roles, &elem(&1, 1), &elem(&1, 0))
    Map.new(assembly.contributors, &{name(&1), Map.get(paths, &1.node_id, [])})
  end

  # what a node is remembered by
  defp name(contributor), do: contributor.equipment_id || contributor.address

  defp node_count([_]), do: "1 node"
  defp node_count(contributors), do: "#{length(contributors)} nodes"

  defp listed(assembly, state, seen) do
    contributors =
      for contributor <- assembly.contributors do
        {_node, connected?} = state.nodes[contributor.node_id]
        Map.put(contributor, :connected?, connected?)
      end

    gone = Map.drop(Map.get(seen, assembly.root, %{}), Enum.map(contributors, &name/1))

    left =
      for {node, paths} <- gone,
          path <- paths,
          not is_map_key(assembly.roles, path),
          into: %{},
          do: {path, node}

    listed = %{
      root: assembly.root,
      reference: "#{assembly.system}:#{assembly.version}",
      description: assembly.description,
      contributors: contributors,
      missing: gone |> Map.keys() |> Enum.sort(),
      left: left,
      problems: assembly.problems,
      rows: [],
      entry: nil
    }

    if assembly.problems == [] do
      views = Systems.views(assembly.node)
      connected? = complete?(listed)
      node = %{assembly.node | equipment_id: node_count(contributors)}
      entries = SystemNav.node_entries(@address, node, views, connected?)
      %{listed | rows: SystemNav.rows(assembly.node, views), entry: List.first(entries)}
    else
      listed
    end
  end
end
