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

  alias SecantService.NodeControl
  alias SecantService.NodeSupervisor
  alias SecantService.NodeValues
  alias SecantService.Systems.Distributed
  alias SecantService.Topics
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems

  @table __MODULE__
  @address "distributed"
  @client_pubsub :secant_client_pubsub
  @client_state_timeout_ms 500
  @retry_ms 1_000
  @pubsub_retry_ms 100

  @typedoc """
  A distributed system as listed: `rows` as `SystemNav.rows/2`, and `entry`
  its tab (`SystemNav.node_entries/4`), nil without a view.
  """
  @type listed :: %{
          root: String.t(),
          reference: String.t(),
          description: String.t() | nil,
          contributors: [map()],
          missing: [String.t()],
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
    with %{} = listed <- Enum.find(list(), &(&1.root == root)),
         {:ok, assembly} <- lookup({:assembly, root}) do
      {:ok, listed, assembly}
    else
      _ -> :error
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

  @doc "The root of a system's path: `\"hotel.slot1\"` → `\"hotel\"`."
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

  @doc "Whether every node of a listed system is there and connected."
  def complete?(listed),
    do: listed.missing == [] and Enum.all?(listed.contributors, & &1.connected?)

  @doc """
  The view match of the system at `path` in an assembly, as
  `SecantServiceWeb.Systems.view/2` gives it, or nil. Its modules are those
  of the nodes, under their own names, and `nodes` has the node of each role.
  """
  def view(%{problems: []} = assembly, path) do
    with %{} = match <- Systems.view(assembly.node, path) do
      contributors = Map.new(assembly.contributors, &{&1.node_id, &1})
      found = Map.new(match.modules, fn {role, m} -> {role, assembly.modules[m.name]} end)

      match
      |> Map.put(:modules, Map.new(found, fn {role, {_id, module}} -> {role, module} end))
      |> Map.put(
        :nodes,
        Map.new(found, fn {role, {id, _}} -> {role, role_node(contributors[id])} end)
      )
    end
  end

  def view(_assembly, _path), do: nil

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
    # equipment ids}; client: the newest state heard of each node
    state = %{nodes: %{}, seen: %{}, reads: %{}, client: %{}, pubsub_ref: nil}
    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state), do: {:noreply, state |> subscribe() |> read_all()}

  @impl true
  def handle_info({:node_services_ready, node_id, _uuid}, state),
    do: {:noreply, read(state, node_id)}

  def handle_info({:node_services_stopped, node_id}, state) do
    state = %{state | client: Map.delete(state.client, node_id)}
    {:noreply, state |> drop(node_id) |> publish()}
  end

  def handle_info({:system_definitions, _generation}, state), do: {:noreply, publish(state)}

  def handle_info({:state_change, address, client_state}, state) do
    case Topics.parse_node_address(address) do
      {:ok, node_id} ->
        state = put_in(state.client[node_id], Map.take(client_state, [:state, :uuid]))
        {:noreply, put_connected(state, node_id, client_state)}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info({:read, node_id}, state), do: {:noreply, read(state, node_id)}
  def handle_info(:subscribe, state), do: {:noreply, state |> subscribe() |> read_all()}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{pubsub_ref: ref} = state) do
    Process.send_after(self(), :subscribe, @pubsub_retry_ms)
    {:noreply, %{state | pubsub_ref: nil, client: %{}}}
  end

  # a read ended without a result
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) when is_map_key(state.reads, ref),
    do: {:noreply, finish_read(state, ref, :error)}

  def handle_info({ref, result}, state) when is_map_key(state.reads, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_read(state, ref, result)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp subscribe(state) do
    with pid when is_pid(pid) <- Process.whereis(@client_pubsub),
         ref = Process.monitor(pid),
         :ok <- subscribe_client() do
      %{state | pubsub_ref: ref}
    else
      _ ->
        Process.send_after(self(), :subscribe, @pubsub_retry_ms)
        state
    end
  end

  defp subscribe_client do
    Phoenix.PubSub.subscribe(@client_pubsub, "state_change")
  rescue
    ArgumentError -> :error
  catch
    :exit, _reason -> :error
  end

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
             do: {:ok, trim(node), client_state(node_id)}
      end)

    put_in(state.reads[task.ref], node_id)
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
    state = %{state | reads: reads}
    running = running_uuid(node_id)

    case result do
      {:ok, %{uuid: uuid} = node, client_state} when uuid == running ->
        # a change heard since the read is newer
        client_state = Map.get(state.client, node_id, client_state)
        state |> put_node(node_id, node, initialized?(client_state, uuid)) |> publish()

      # stopped, or another session, whose own start is read; else busy
      _ ->
        if running != nil and node_id not in Map.values(reads),
          do: Process.send_after(self(), {:read, node_id}, @retry_ms)

        state
    end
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
    assemblies = Distributed.assemble(for {id, {node, _}} <- state.nodes, do: {id, node})
    seen = seen(state, assemblies)

    distributed =
      Enum.filter(assemblies, fn assembly ->
        length(assembly.contributors) > 1 or is_map_key(seen, assembly.root) or
          assembly.similar != []
      end)

    list = Enum.map(distributed, &listed(&1, state, seen))
    before = list()

    # the assemblies before the list that leads to them
    :ets.insert(@table, Enum.map(distributed, &{{:assembly, &1.root}, &1}))
    :ets.insert(@table, {:list, list})
    roots = Enum.map(list, & &1.root)
    for %{root: root} <- before, root not in roots, do: :ets.delete(@table, {:assembly, root})

    if list != before do
      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        Topics.distributed_systems(),
        :distributed_systems
      )
    end

    %{state | seen: seen}
  end

  # Services can end without a `:node_services_stopped`, when the NodeManager
  # is down as well
  defp drop_dead(state) do
    nodes = Map.filter(state.nodes, fn {id, {node, _}} -> running_uuid(id) == node.uuid end)
    %{state | nodes: nodes}
  end

  # The nodes that contributed to each distributed system so far, without
  # those that are running and no longer do.
  defp seen(state, assemblies) do
    running = for {_, {node, _}} <- state.nodes, do: node.equipment_id
    now = Map.new(assemblies, &{&1.root, Enum.map(&1.contributors, fn c -> c.equipment_id end)})
    valid = for %{problems: [], root: root} <- assemblies, into: %{}, do: {root, now[root]}

    state.seen
    |> Map.new(fn {root, ids} -> {root, ids -- (running -- Map.get(now, root, []))} end)
    |> Map.merge(valid, fn _root, before, now -> Enum.uniq(before ++ now) end)
    |> Map.filter(fn {_root, ids} -> length(ids) > 1 end)
  end

  defp node_count([_]), do: "1 node"
  defp node_count(contributors), do: "#{length(contributors)} nodes"

  defp listed(assembly, state, seen) do
    contributors =
      for contributor <- assembly.contributors do
        {_node, connected?} = state.nodes[contributor.node_id]
        Map.put(contributor, :connected?, connected?)
      end

    present = Enum.map(contributors, & &1.equipment_id)

    listed = %{
      root: assembly.root,
      reference: "#{assembly.system}:#{assembly.version}",
      description: assembly.description,
      contributors: contributors,
      missing: Enum.sort(Map.get(seen, assembly.root, []) -- present),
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
