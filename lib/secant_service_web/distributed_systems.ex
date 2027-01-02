defmodule SecantServiceWeb.DistributedSystems do
  @moduledoc """
  The distributed systems (draft RFC-110) of the running nodes, assembled by
  `SecantService.Systems.Distributed` and matched to views.

  They are assembled again with every change of the nodes or the definitions, which
  `SecantService.Topics.distributed_systems/0` announces.

  A system is *distributed* once two nodes have contributed to it, and is remembered
  (also in the database, `SecantService.DistributedSystems`) until it is forgotten
  (`forget/1`), however many of its nodes are there. Those that are not are `missing`.
  A running node whose description no longer has the system leaves it, and a system
  without any node is gone.

  A system is in `conflict` when two nodes provide one role, or one of a missing
  node, or disagree on the type or version of a system. A node that does not
  belong to the system counts only while it is connected, since one that is
  switched off keeps its services. A remembered system is then assembled from
  the nodes that belong to it alone, and nothing but `stop` may be sent from its
  pages and those of its nodes' parts (`lock/3`).

  An assembly with `problems` gets no view, and its parts stay listed as systems
  of their nodes. Roots whose names differ only in case are such a problem; for a
  remembered system they are only a notice (`notices`).
  """
  use GenServer

  require Logger

  alias SecantService.Acquisition
  alias SecantService.ClientNode
  alias SecantService.DistributedSystems, as: Records
  alias SecantService.NodeGroups
  alias SecantService.NodeSupervisor
  alias SecantService.NodeValues
  alias SecantService.Systems.Distributed
  alias SecantService.Topics
  alias SecantServiceWeb.ClientSubscription
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems

  @table __MODULE__
  @address "distributed"
  @db_retry_ms 5_000
  # how long a stop of the service waits for what is being stored
  @db_stop_ms 2_000
  @retry_ms Application.compile_env(:secant_service, :distributed_system_read_retry, 1_000)

  @typedoc """
  A distributed system as listed: `rows` as `SystemNav.rows/3`, and `entry`
  as `SystemNav.node_entries/5`, nil without a view. `left` leads from the paths
  of the roles that went with a missing node to that node. `last_seen` has when
  a missing node was last there, if known. `stale` are the addresses at which a
  contributor was before: disconnected nodes with its equipment id that still
  have services.
  """
  @type listed :: %{
          root: String.t(),
          reference: String.t(),
          description: String.t() | nil,
          contributors: [map()],
          missing: [String.t()],
          stale: [String.t()],
          left: %{String.t() => String.t()},
          last_seen: %{String.t() => DateTime.t()},
          problems: [String.t()],
          notices: [String.t()],
          conflict: conflict() | nil,
          known?: boolean(),
          rows: [map()],
          entry: map() | nil
        }

  @typedoc """
  Why a system is locked: `parties` are all nodes declaring it, `belongs` the
  names of those it is remembered with, and `forget` those of them that are not
  connected and whose role another node provides.
  """
  @type conflict :: %{
          reasons: [String.t()],
          parties: [%{name: String.t(), address: String.t()}],
          belongs: [String.t()],
          forget: [String.t()]
        }

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "What a distributed system has in place of a node address."
  def address, do: @address

  @doc "The distributed systems, valid or not, by root name."
  @spec list() :: [listed()]
  def list do
    case lookup(:list) do
      {:ok, list} -> list
      :error -> []
    end
  end

  @doc """
  The `list/0` entry of the distributed system `root` and its assembly, nil when
  no node that belongs to it is running.
  """
  @spec fetch(String.t()) :: {:ok, listed(), Distributed.t() | nil} | :error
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
  The nodes' parts of the valid distributed systems in `list`, as a set of
  `{address, local_name}`, also at the addresses a node was at before.
  """
  def hidden(list) do
    for %{problems: []} = listed <- list,
        address <- Enum.map(listed.contributors, & &1.address) ++ listed.stale,
        into: MapSet.new(),
        do: {address, listed.root}
  end

  def parts(list, address),
    do: for({^address, name} <- hidden(list), do: name) |> Enum.sort()

  @doc """
  The systems of `node` at `address`, subsystems included, that are there only as
  part of a valid distributed system: `%{local_name => path in that system}`.
  """
  def assembled(list, address, node) do
    case parts(list, address) do
      [] ->
        %{}

      parts ->
        only_in(node, parts)
    end
  end

  defp only_in(node, parts) do
    rows = SystemNav.rows(node, %{}, parts)

    rows
    |> Enum.filter(&(&1.ancestors == [] and &1.local_name in parts))
    |> Enum.flat_map(&part_paths(node, &1.local_name))
    # the first path of a name counts
    |> Enum.reverse()
    |> Map.new()
    |> Map.drop(own(rows, parts))
  end

  @doc """
  The conflict that locks the page of a system of `node`, or of the distributed
  system at the path `local_name`, or nil. A system that the node also has outside
  of its part is not locked.
  """
  @spec lock(String.t(), map() | nil, String.t()) :: conflict() | nil
  def lock(@address, _node, path) do
    root = root(path)
    Enum.find_value(list(), &(&1.root == root && &1.conflict))
  end

  def lock(address, node, local_name) do
    contested =
      for %{conflict: %{parties: parties} = conflict, root: root} <- list(),
          Enum.any?(parties, &(&1.address == address)),
          into: %{},
          do: {root, conflict}

    if contested != %{} and node != nil do
      case only_in(node, Map.keys(contested)) do
        %{^local_name => path} -> contested[root(path)]
        _ -> nil
      end
    end
  end

  @doc """
  Removes the retired node `name` from the system `root`, until it connects with
  its part again. Refused with `:connected` while it is there.
  """
  @spec forget_node(String.t(), String.t()) :: :ok | {:error, forget_error()}
  def forget_node(root, name), do: call_forget({root, name})

  @doc """
  Forgets the system `root`. Refused with `:connected` while two of its nodes
  are, since it would be remembered again at once.
  """
  @spec forget(String.t()) :: :ok | {:error, forget_error()}
  def forget(root), do: call_forget({root, :all})

  @type forget_error :: :connected | :unknown | :unavailable

  # the answer waits for the database
  defp call_forget(what) do
    GenServer.call(__MODULE__, {:forget, what}, 20_000)
  catch
    :exit, _reason -> {:error, :unavailable}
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

  defp own(rows, parts) do
    for row <- rows,
        (List.first(row.ancestors) || row.local_name) not in parts,
        do: row.local_name
  end

  @doc "How many nodes belong to a listed system, there or missing."
  def size(listed), do: length(listed.contributors) + length(listed.missing)

  def complete?(listed),
    do: listed.missing == [] and Enum.all?(listed.contributors, & &1.connected?)

  @doc """
  The view match of the system at `path` in an assembly, as
  `SecantServiceWeb.Systems.view/2` gives it, or nil. In addition,

    * `modules` are those of the nodes, under their own names;
    * `nodes` has the node of each role;
    * `sources` has the acquisition and activity sources of the nodes' modules,
      by `{uuid, module}`;
    * in `absent`, a role that went with a node in `left` (of `t:listed/0`) is
      `{:left, equipment_id}`.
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

  @impl true
  def init(_opts) do
    # the loss of a subscription must not end it (`ClientSubscription`)
    Process.flag(:trap_exit, true)
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    :ets.insert(@table, {:list, []})

    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())

    state = %{
      # %{node_id => {description, connected?}}
      nodes: %{},
      # %{uuid => `sources/1`}
      sources: %{},
      # %{task ref => node_id}
      reads: %{},
      # the newest state heard of each node that is being read
      client: %{},
      subscribed?: false,
      known: %{},
      # when nodes that are gone were last there, by name
      last_seen: %{},
      # what is in the database, nil until it was read
      stored: nil,
      # `{what, task}` of the one task that uses the database
      db: nil,
      # `{what, from}` of those who wait for something to be forgotten
      forgets: [],
      # whether the database failed last
      failed?: false
    }

    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state) do
    # after a crash the pages still show what the process before had found
    broadcast()
    {:noreply, state |> subscribe() |> read_all()}
  end

  @impl true
  def handle_call({:forget, what}, from, state),
    do: {:noreply, sync(%{state | forgets: state.forgets ++ [{what, from}]})}

  @impl true
  # a task told to shut down ends at once, in the middle of a query
  def terminate(_reason, %{db: {_what, task}}),
    do: Task.yield(task, @db_stop_ms) || Task.shutdown(task, :brutal_kill)

  def terminate(_reason, _state), do: :ok

  @impl true
  def handle_info({:node_services_ready, node_id, _uuid}, state),
    do: {:noreply, read(state, node_id)}

  def handle_info({:node_services_stopped, node_id}, state),
    do: {:noreply, state |> drop(node_id) |> publish()}

  def handle_info({:system_definitions, _generation}, state), do: {:noreply, publish(state)}

  # a client process that restarted announces its node as new
  def handle_info({event, address, %{} = client_state}, state)
      when event in [:state_change, :new_node] do
    case Topics.parse_node_address(address) do
      {:ok, node_id} ->
        {:noreply, state |> hear(node_id, client_state) |> put_connected(node_id, client_state)}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info({:read, node_id}, state), do: {:noreply, read(state, node_id)}

  def handle_info(:subscribe_client_pubsub, state) do
    state = subscribe(state)
    {:noreply, if(state.subscribed?, do: read_all(state), else: state)}
  end

  def handle_info({:EXIT, _pid, _reason}, state) do
    cond do
      # a restart subscribes again and reads everything
      ClientSubscription.lost?(SecantService.PubSub) ->
        {:stop, {:shutdown, :subscriptions_lost}, state}

      state.subscribed? and ClientSubscription.lost?() ->
        ClientSubscription.retry()
        {:noreply, %{state | subscribed?: false, client: %{}}}

      true ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) when is_map_key(state.reads, ref),
    do: {:noreply, finish_read(state, ref, :error)}

  def handle_info({ref, result}, state) when is_map_key(state.reads, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_read(state, ref, result)}
  end

  def handle_info({ref, result}, %{db: {what, %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, stored(%{state | db: nil}, what, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{db: {what, %{ref: ref}}} = state),
    do: {:noreply, stored(%{state | db: nil}, what, {:error, reason})}

  def handle_info(:retry_db, state), do: {:noreply, sync(%{state | failed?: false})}

  def handle_info(_message, state), do: {:noreply, state}

  defp subscribe(state),
    do: %{state | subscribed?: ClientSubscription.subscribe([:new_node, :state_change])}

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

  # in a task, so that a slow node delays no other
  defp read(state, node_id) do
    task =
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
        with {:ok, node} <- NodeValues.get_node_db(node_id),
             do: {:ok, trim(node), sources(node), client_state(node_id)}
      end)

    # only the latest read counts, and it finds newer things than were heard before
    {earlier, reads} = Map.split_with(state.reads, fn {_ref, id} -> id == node_id end)
    for {ref, _} <- earlier, do: Process.demonitor(ref, [:flush])

    %{
      state
      | reads: Map.put(reads, task.ref, node_id),
        client: Map.delete(state.client, node_id)
    }
  end

  @doc """
  The acquisition and activity sources of all modules of a node, for `view/3`; none
  for a description that breaks this, so that its node is still assembled.
  """
  def sources(node) do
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
    case ClientNode.last_state(node_id) do
      {:ok, state} -> Map.take(state, [:state, :uuid])
      :error -> nil
    end
  end

  @doc "`node` without the large blobs that no system needs."
  def trim(node) do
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
        # what was heard since the read began is newer, if it is of this session
        client_state = if match?(%{uuid: ^uuid}, heard), do: heard, else: client_state
        state = put_in(state.sources[uuid], sources)
        state |> put_node(node_id, node, initialized?(client_state, uuid)) |> publish()

      # the node was busy, or has another session by now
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

  defp drop(state, node_id), do: drop_nodes(state, &(&1 == node_id))

  defp drop_nodes(state, gone?) do
    {gone, nodes} = Map.split_with(state.nodes, fn {id, _} -> gone?.(id) end)
    now = DateTime.utc_now()
    left = Map.new(gone, fn {id, {node, _}} -> {node_name(id, node), now} end)
    %{state | nodes: nodes, last_seen: Map.merge(state.last_seen, left)}
  end

  defp initialized?(%{state: :initialized, uuid: uuid}, uuid), do: true
  defp initialized?(_client_state, _uuid), do: false

  defp publish(state) do
    state = drop_dead(state)
    nodes = for {id, {node, _}} <- state.nodes, do: {id, node}
    disconnected = for {id, {_, false}} <- state.nodes, do: id

    everyone =
      for assembly <- Distributed.assemble(nodes, disconnected),
          counted = counted(assembly, nodes, state, disconnected),
          into: %{},
          do: {assembly.root, counted}

    state = %{state | known: still_declared(state.known, everyone, nodes)}

    found =
      (Map.keys(everyone) ++ Map.keys(state.known))
      |> Enum.uniq()
      |> Enum.sort_by(&SecantService.Systems.natural_key/1)
      |> Enum.flat_map(fn root ->
        only = &assemble(&1, disconnected, root)
        judge(root, everyone[root], state.known[root], nodes, state, only)
      end)

    state = Enum.reduce(found, state, &remember/2)

    entries =
      for {root, assembly, conflict} <- found do
        assembly = assembly && Map.put(assembly, :sources, sources_of(assembly, state))
        {{:assembly, root}, {listed(root, assembly, conflict, state), assembly}}
      end

    list = for {_key, {listed, _assembly}} <- entries, do: listed
    before = list()

    # the assemblies first, as the list leads to them
    :ets.insert(@table, entries)
    :ets.insert(@table, {:list, list})
    roots = Enum.map(list, & &1.root)
    for %{root: root} <- before, root not in roots, do: :ets.delete(@table, {:assembly, root})

    if list != before, do: broadcast()

    sync(state)
  end

  # The assembly without the nodes that are not connected and do not belong to
  # the system. Until the database was read, nobody knows who belongs.
  defp counted(assembly, nodes, state, disconnected) do
    members = if known = state.known[assembly.root], do: known.nodes, else: %{}

    outside =
      for contributor <- assembly.contributors,
          contributor.node_id in disconnected,
          state.stored != nil and not is_map_key(members, name(contributor)),
          do: contributor.node_id

    if outside == [] do
      assembly
    else
      nodes
      |> Enum.reject(fn {id, _node} -> id in outside end)
      |> assemble(disconnected, assembly.root)
    end
  end

  defp assemble(nodes, disconnected, root),
    do: nodes |> Distributed.assemble(disconnected) |> Enum.find(&(&1.root == root))

  defp still_declared(known, everyone, nodes) do
    running = Enum.uniq(for {id, node} <- nodes, do: node_name(id, node))

    known
    |> Map.new(fn {root, system} ->
      {root, %{system | nodes: Map.drop(system.nodes, running -- names(everyone[root]))}}
    end)
    |> Map.reject(fn {_root, system} -> system.nodes == %{} end)
  end

  # `[{root, assembly, conflict}]` of a distributed system, `[]` of one that is
  # just its node's. `everyone` is the assembly of all nodes declaring it.
  defp judge(root, nil, _known, _nodes, _state, _assemble), do: [{root, nil, nil}]

  defp judge(root, everyone, nil, _nodes, _state, _assemble) do
    several? = length(everyone.contributors) > 1

    cond do
      several? and Distributed.clashes(everyone) != [] ->
        [{root, everyone, conflict(Distributed.clashes(everyone), everyone, [], [])}]

      several? or everyone.similar != [] ->
        [{root, everyone, nil}]

      true ->
        []
    end
  end

  defp judge(root, everyone, known, nodes, state, assemble) do
    present = names(everyone)

    provided =
      for {id, node} <- nodes,
          name = node_name(id, node),
          name in present,
          %{roles: roles} <- [assemble.([{id, node}])],
          path <- Map.keys(roles),
          do: {path, name}

    # `{path, who it belongs to, who provides it}`, of nodes that are not connected
    taken =
      for {name, %{roles: roles}} <- known.nodes,
          not connected?(state, name),
          {path, other} <- provided,
          other != name,
          path in roles,
          do: {path, name, other}

    reasons =
      Distributed.clashes(everyone) ++
        for {path, name, other} <- Enum.sort(taken), name not in present do
          "#{path} belongs to #{name}, which is missing, and is provided by #{other}"
        end

    if reasons == [] do
      # a name that differs in case is only worth a notice here
      [{root, %{everyone | problems: []}, nil}]
    else
      members =
        Enum.filter(nodes, fn {id, node} -> is_map_key(known.nodes, node_name(id, node)) end)

      assembly = assemble.(members)
      forget = for({_path, name, _other} <- taken, do: name) |> Enum.uniq() |> Enum.sort()
      conflict = conflict(reasons, everyone, Map.keys(known.nodes), forget)
      [{root, assembly && %{assembly | problems: Distributed.clashes(assembly)}, conflict}]
    end
  end

  defp conflict(reasons, everyone, belongs, forget) do
    parties = for c <- everyone.contributors, do: %{name: name(c), address: c.address}
    %{reasons: reasons, parties: parties, belongs: Enum.sort(belongs), forget: forget}
  end

  defp connected?(state, name) do
    Enum.any?(state.nodes, fn {id, {node, connected?}} ->
      connected? and node_name(id, node) == name
    end)
  end

  defp remember({root, %{problems: []} = assembly, nil}, %{stored: %{}} = state) do
    before = Map.get(state.known, root, %{nodes: %{}, sessions: %{}})
    now = DateTime.utc_now()

    known =
      assembly
      |> Map.take([:system, :version, :description])
      |> Map.merge(%{
        nodes: Map.merge(before.nodes, provided(assembly)),
        sessions:
          Enum.reduce(assembly.contributors, before.sessions, &Map.put_new(&2, &1.uuid, now))
      })

    put_in(state.known[root], known)
  end

  defp remember(_found, state), do: state

  defp sync(%{db: nil, stored: nil, failed?: false} = state),
    do: use_db(state, :load, & &1.load())

  defp sync(%{db: nil, stored: nil, forgets: [_ | _]} = state),
    do: answer_all(state, {:error, :unavailable})

  defp sync(%{db: nil, forgets: [{{root, name}, from} | rest]} = state)
       when state.stored != nil do
    case may_forget(state, root, name) do
      :ok ->
        use_db(%{state | forgets: rest}, {:forget, root, name, from}, fn
          records when name == :all -> records.forget(root)
          records -> records.forget_node(root, name)
        end)

      error ->
        GenServer.reply(from, error)
        sync(%{state | forgets: rest})
    end
  end

  defp sync(%{db: nil, failed?: false, stored: %{} = stored} = state) do
    changed = Map.reject(state.known, fn {root, known} -> stored[root] == known end)
    gone = Map.keys(stored) -- Map.keys(state.known)

    if changed == %{} and gone == [] do
      state
    else
      # each by itself: one that cannot be stored holds up no other
      changes = Map.merge(changed, Map.new(gone, &{&1, nil}))
      use_db(state, :store, fn records -> Enum.map(changes, &store(records, &1)) end)
    end
  end

  defp sync(state), do: state

  defp store(records, {root, nil}), do: {root, nil, records.forget(root)}
  defp store(records, {root, known}), do: {root, known, records.remember(root, known)}

  defp use_db(state, what, fun) do
    case Application.get_env(:secant_service, :distributed_system_records, Records) do
      # tests without nodes have no database for it
      nil ->
        answer_all(state, {:error, :unavailable})

      records ->
        task = Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn -> fun.(records) end)
        %{state | db: {what, task}}
    end
  end

  defp answer_all(state, answer) do
    for {_what, from} <- state.forgets, do: GenServer.reply(from, answer)
    %{state | forgets: []}
  end

  defp stored(state, :load, {:ok, known, last_recorded}) do
    publish(%{
      state
      | known: known,
        stored: known,
        last_seen: Map.merge(last_recorded, state.last_seen)
    })
  end

  defp stored(state, :store, results) when is_list(results) do
    stored =
      Enum.reduce(results, state.stored, fn
        {root, nil, :ok}, acc -> Map.delete(acc, root)
        {root, known, :ok}, acc -> Map.put(acc, root, known)
        _failed, acc -> acc
      end)

    state = %{state | stored: stored}

    case for({_, _, {:error, reason}} <- results, do: reason) do
      [] -> sync(state)
      [reason | _] -> db_failed(state, reason)
    end
  end

  defp stored(state, {:forget, root, :all, from}, :ok) do
    known = Map.delete(state.known, root)
    forgotten(%{state | known: known, stored: Map.delete(state.stored, root)}, from)
  end

  defp stored(state, {:forget, root, name, from}, :ok) do
    forget = fn
      %{^root => system} = systems ->
        %{systems | root => %{system | nodes: Map.delete(system.nodes, name)}}

      systems ->
        systems
    end

    forgotten(%{state | known: forget.(state.known), stored: forget.(state.stored)}, from)
  end

  defp stored(state, {:forget, _root, _name, from}, {:error, reason}) do
    GenServer.reply(from, {:error, :unavailable})
    db_failed(state, reason)
  end

  defp stored(state, _what, {:error, reason}), do: db_failed(state, reason)

  defp forgotten(state, from) do
    state = publish(state)
    # only now, when the pages have it
    GenServer.reply(from, :ok)
    state
  end

  defp db_failed(state, reason) do
    Logger.warning("distributed systems: the database failed, trying again: #{inspect(reason)}")
    retry = Application.get_env(:secant_service, :distributed_system_records_retry, @db_retry_ms)
    Process.send_after(self(), :retry_db, retry)
    sync(%{state | failed?: true})
  end

  defp may_forget(state, root, name) do
    nodes = if known = state.known[root], do: Map.keys(known.nodes), else: []
    connected = Enum.filter(nodes, &connected?(state, &1))

    cond do
      nodes == [] or (name != :all and name not in nodes) -> {:error, :unknown}
      name == :all and length(connected) > 1 -> {:error, :connected}
      name in connected -> {:error, :connected}
      true -> :ok
    end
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

  # services can end without `:node_services_stopped`, when the NodeManager is down as well
  defp drop_dead(state) do
    state = drop_nodes(state, fn id -> running_uuid(id) != elem(state.nodes[id], 0).uuid end)
    uuids = for {_id, {node, _}} <- state.nodes, do: node.uuid

    %{state | sources: Map.take(state.sources, uuids)}
  end

  defp provided(assembly) do
    paths = Enum.group_by(assembly.roles, &elem(&1, 1), &elem(&1, 0))

    Map.new(assembly.contributors, fn contributor ->
      roles = paths |> Map.get(contributor.node_id, []) |> Enum.sort()
      {name(contributor), %{address: contributor.address, roles: roles}}
    end)
  end

  # what a node is remembered by
  defp name(contributor), do: NodeGroups.name(contributor.equipment_id, contributor.address)

  defp node_name(node_id, node),
    do: NodeGroups.name(node.equipment_id, Topics.node_address(node_id))

  defp names(nil), do: []
  defp names(assembly), do: Enum.map(assembly.contributors, &name/1)

  defp node_count([_]), do: "1 node"
  defp node_count(contributors), do: "#{length(contributors)} nodes"

  defp listed(root, nil, conflict, state) do
    nothing = %{contributors: [], roles: %{}, problems: [], similar: [], root: root}
    listed(root, Map.merge(state.known[root], nothing), conflict, state)
  end

  defp listed(root, assembly, conflict, state) do
    known = Map.get(state.known, root, %{nodes: %{}})

    contributors =
      for contributor <- assembly.contributors do
        {_node, connected?} = state.nodes[contributor.node_id]
        Map.put(contributor, :connected?, connected?)
      end

    gone = Map.drop(known.nodes, Enum.map(contributors, &name/1))

    left =
      for {node, %{roles: paths}} <- gone,
          path <- paths,
          not is_map_key(assembly.roles, path),
          into: %{},
          do: {path, node}

    put_view(
      %{
        root: root,
        reference: "#{assembly.system}:#{assembly.version}",
        description: assembly.description,
        contributors: contributors,
        missing: gone |> Map.keys() |> Enum.sort(),
        stale: stale(root, contributors, state),
        last_seen: Map.take(state.last_seen, Map.keys(gone)),
        left: left,
        problems: assembly.problems,
        notices: notices(assembly),
        conflict: conflict,
        known?: is_map_key(state.known, root),
        rows: [],
        entry: nil
      },
      assembly
    )
  end

  # `Distributed.assemble/2` takes one node of each equipment id
  defp stale(root, contributors, state) do
    ids = for %{equipment_id: id} when id not in [nil, ""] <- contributors, do: id
    taken = Enum.map(contributors, & &1.node_id)

    Enum.sort(
      for {node_id, {node, false}} <- state.nodes,
          node.equipment_id in ids and node_id not in taken,
          root in Distributed.roots(node),
          do: Topics.node_address(node_id)
    )
  end

  defp put_view(%{problems: [], contributors: [_ | _]} = listed, assembly) do
    views = Systems.views(assembly.node)
    node = %{assembly.node | equipment_id: node_count(listed.contributors)}
    connection = %{SystemNav.connection(nil, nil) | online?: complete?(listed)}
    entries = SystemNav.node_entries(@address, node, views, connection)
    %{listed | rows: SystemNav.rows(assembly.node, views), entry: List.first(entries)}
  end

  defp put_view(listed, _assembly), do: listed

  defp notices(%{problems: [], similar: similar, root: root}),
    do: Enum.map(similar, &Distributed.spelling_problem(root, &1))

  defp notices(_assembly), do: []
end
