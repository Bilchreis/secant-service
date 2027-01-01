defmodule SecantService.NodeManager do
  @moduledoc """
  Keeps the per-node services (`SecantService.NodeServices`) and the `SecNode`
  database records in line with the SEC nodes known to `secant_client`.

  Invariant: for every node that `secant_client` has described, the running
  NodeServices were started from the `SecNode` record whose uuid equals the
  client's *current* uuid for that node. `secant_client` issues a new uuid
  whenever the description of a node changes, so a uuid mismatch means the
  services hold an outdated description and are restarted from the new record.
  The record they replace is archived.

  When this fails (e.g. the database is briefly unavailable, or a node without
  services does not say what it is), all nodes are synced again after a short
  delay, backing off up to a minute between tries.

  The services of every node are monitored. When they go down while the
  client still has the node (they crashed more often than their supervisor
  restarts them, or the `NodeSupervisor` itself was restarted), they are
  started again after a short delay that doubles, up to a minute, for as long
  as they keep going down. Without this the node would stay connected and
  active but unrecorded until the next periodic sync.

  The client does the same for the processes of a node, but gives the node up
  when they crash too often (more than 3 times in 5 s). It still remembers
  such a node, and its session stays active, so it is started again here, with
  pauses that double in the same way. The client continues the session, which
  then only has a gap.

  The running services are the source of truth for "which uuid is live", so no
  separate bookkeeping is kept here that could drift out of sync.

  This is the only place that ends a session (moves its record out of
  `:active`), and every sync checks the records against what runs:

    * an `:active` record whose services do not run, and that the client does
      not report as current, is archived. After a restart of the service the
      client has the nodes of all active records again before the first sync
      (`SecantService.Recording`), and reports each under the uuid of its
      record, also while it can't be reached. So its session continues.
    * a record the client still reports as current but that is no longer
      `:active` is reactivated before its services start, so a session that
      keeps recording is never cleaned up or purged.

  Whenever services for a node have been (re)started or stopped, this is
  broadcast on `SecantService.PubSub`, topic `SecantService.Topics.node_services/0`:

    * `{:node_services_ready, node_id, uuid}`
    * `{:node_services_stopped, node_id}`
    * `{:node_closed, node_id}`: the client no longer has the node

  so that LiveViews can reload the node description and values, and drop a
  node that is gone. Stopped services alone don't mean that: they may be about
  to start again.

  ## Closing nodes

  The client keeps trying to reconnect to a node until it is told to stop.
  `close_nodes/1` does that for nodes that are not connected. Asking a node's
  state machine and stopping it can take seconds, so a task does it for
  several nodes at a time; this process then stops the services of each,
  archives its session and says that it is closed. The client goes first,
  since services that stop while it still has the node are started again.
  """
  use GenServer
  require Logger

  alias SecantService.AcquisitionRecorder.Finaliser
  alias SecantService.DescribeMessageTransformer
  alias SecantService.KnownNodes
  alias SecantService.NodeSupervisor
  alias SecantService.SecNodes
  alias SecantService.SecNodes.SecNode

  @pubsub_name :secant_client_pubsub
  # Periodic safety-net sync; events (new node, description change) are the primary trigger
  @check_interval :timer.minutes(10)
  # Asking a node for its state is only waiting, and one that is stuck in a
  # handshake must not hold up the others
  @state_concurrency 100
  @max_retry_interval :timer.minutes(1)
  # Services that ran this long after a restart start over at the short delay
  @stable_after :timer.minutes(1)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Trigger an asynchronous sync of all nodes."
  def sync_nodes do
    GenServer.cast(__MODULE__, :sync_nodes)
  end

  @doc "Sync all nodes and wait until it is done."
  def sync_nodes!(timeout \\ 60_000) do
    GenServer.call(__MODULE__, :sync_nodes, timeout)
  end

  @doc """
  Closes those of the nodes that are not connected (see `closable?/1`) when
  their turn comes: no more attempts to connect, services stopped, session
  archived. Returns at once; the caller is sent

      {:nodes_closed, %{closed: [node_id], kept: [node_id]}}

  when all are done. A node that is gone already counts as closed.
  """
  @spec close_nodes([SecantService.Topics.node_id()]) :: :ok
  def close_nodes(node_ids), do: GenServer.cast(__MODULE__, {:close_nodes, node_ids, self()})

  @doc """
  Whether a node with this client state can be closed: it is disconnected, or
  accepts the connection without answering the handshake.
  """
  def closable?(%{state: state}), do: state in [:disconnected, :could_not_initialize]
  def closable?(_), do: false

  @impl true
  def init(opts) do
    Phoenix.PubSub.subscribe(@pubsub_name, "descriptive_data_change")
    Phoenix.PubSub.subscribe(@pubsub_name, "new_node")

    if Keyword.get(opts, :periodic_sync, true) do
      send(self(), :periodic_sync)
    end

    # Monitor services that outlived a previous NodeManager
    for {node_id, pid} <- NodeSupervisor.list_services(), do: monitor_services(node_id, pid)

    schedule_missing_check()

    # `missing`: node_id => %{pause:, due:, started_at:}. `due`: when it may be
    # started again, nil once it was
    {:ok, %{retry_delay: nil, restarts: %{}, missing: %{}}}
  end

  @impl true
  def handle_call(:sync_nodes, _from, state) do
    result = guarded(&sync_all/0)
    {:reply, result, maybe_retry(result, state)}
  end

  # From the task closing nodes: the client stopped this one. Discovery may
  # have started it again since, as a new session.
  def handle_call({:client_stopped, node_id, uuid}, _from, state) do
    fun = if client_node?(node_id), do: &replace_session/2, else: &drop_node/2
    {:reply, :ok, attempt(fn -> fun.(node_id, uuid) end, state)}
  end

  @impl true
  def handle_cast(:sync_nodes, state) do
    {:noreply, attempt(&sync_all/0, state)}
  end

  def handle_cast({:close_nodes, node_ids, caller}, state) do
    Task.Supervisor.start_child(SecantService.TaskSupervisor, fn ->
      send(caller, {:nodes_closed, close_clients(node_ids)})
    end)

    # not started again while they are being closed
    {:noreply, %{state | missing: Map.drop(state.missing, node_ids)}}
  end

  def handle_cast(_message, state) do
    {:noreply, state}
  end

  @impl true
  def handle_info(:periodic_sync, state) do
    state = attempt(&sync_all/0, state)
    Process.send_after(self(), :periodic_sync, @check_interval)
    {:noreply, state}
  end

  def handle_info(:retry_sync, %{retry_delay: delay} = state) do
    case guarded(&sync_all/0) do
      :ok ->
        {:noreply, %{state | retry_delay: nil}}

      _error ->
        next = min(delay * 2, @max_retry_interval)
        Logger.warning("NodeManager: sync still failing, retrying in #{next} ms")
        Process.send_after(self(), :retry_sync, next)
        {:noreply, %{state | retry_delay: next}}
    end
  end

  def handle_info(:check_missing, state) do
    state = start_missing(state)
    schedule_missing_check()
    {:noreply, state}
  end

  def handle_info({:new_node, _pubsub_topic, :connection_failed}, state) do
    {:noreply, state}
  end

  def handle_info({:new_node, _pubsub_topic, node_state}, state) do
    Logger.info(
      "Node #{node_state.equipment_id} connected at #{node_state.host}:#{node_state.port}"
    )

    # Only this node: a sync of all nodes asks every state machine for its
    # state, so connecting many nodes would take quadratic time.
    {:noreply, attempt(fn -> sync_node(node_state.node_id) end, state)}
  end

  def handle_info({:description_change, _pubsub_topic, node_state}, state) do
    Logger.debug("Description change for node: #{node_state.equipment_id}")

    # The message is a snapshot; when it is processed the node may already have
    # moved on to yet another description, so act on the current state. When
    # the state machine does not answer, it is asked again: restarting from the
    # snapshot could end the session that is live.
    {:noreply, change_description(state, node_state.node_id, retry_interval())}
  end

  def handle_info({:retry_description, node_id, delay}, state) do
    # one the client gave up is started again, which syncs it
    if client_node?(node_id),
      do: {:noreply, change_description(state, node_id, delay)},
      else: {:noreply, state}
  end

  # The services of a node went down. Stopped on purpose they are either
  # replaced already (new description) or the client no longer has the node.
  def handle_info({{:services_down, node_id}, _ref, :process, _pid, _reason}, state) do
    running = NodeSupervisor.get_services_pid(node_id)

    cond do
      # also when the NodeSupervisor restarted them itself: watch the new ones
      running != nil ->
        monitor_services(node_id, running)
        {:noreply, state}

      not client_node?(node_id) ->
        {:noreply, state}

      true ->
        {:noreply, restart_later(state, node_id)}
    end
  end

  def handle_info({:restart_services, node_id}, state) do
    if client_node?(node_id),
      do: {:noreply, attempt(fn -> sync_node(node_id) end, state)},
      else: {:noreply, state}
  end

  # Late replies of timed out get_state calls, and anything else
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private functions

  defp attempt(fun, state), do: maybe_retry(guarded(fun), state)

  # Schedules a full sync after a failed attempt, unless one is pending already.
  # The sync compares uuids of all nodes, so it also completes a failed
  # description change.
  defp maybe_retry(:ok, state), do: state
  defp maybe_retry(_error, %{retry_delay: delay} = state) when delay != nil, do: state

  defp maybe_retry(_error, state) do
    delay = retry_interval()
    Logger.warning("NodeManager: sync failed, retrying in #{delay} ms")
    Process.send_after(self(), :retry_sync, delay)
    %{state | retry_delay: delay}
  end

  defp guarded(fun) do
    fun.()
  rescue
    e in [DBConnection.OwnershipError] ->
      Logger.warning("NodeManager: sync skipped (no DB connection available)")
      {:error, e}

    e ->
      if Exception.message(e) =~ "OwnershipError" do
        Logger.warning("NodeManager: sync skipped (no DB connection available)")
      else
        Logger.error("NodeManager: sync failed: #{Exception.format(:error, e, __STACKTRACE__)}")
      end

      {:error, e}
  catch
    # a process that was asked is gone or did not answer in time
    :exit, reason ->
      Logger.error("NodeManager: sync failed: #{Exception.format(:exit, reason, __STACKTRACE__)}")
      {:error, {:exit, reason}}
  end

  # Brings the services of one node in line with its current state. The node
  # may have moved on since the event that led here, so the state is read
  # again. When the state machine does not answer, the retry sync picks it up.
  defp sync_node(node_id) do
    case fetch_node_state(node_id) do
      {:ok, current} -> if described?(current), do: ensure_services(current), else: :ok
      :error -> {:error, :unreachable}
    end
  end

  # Tried again for this node until it is done. A sync of all is not enough: it
  # leaves a node that does not answer alone as long as it has services, also
  # those of its previous description. But if it failed after it stopped those,
  # only a sync of all still finds their session, to archive it.
  defp change_description(state, node_id, delay) do
    result = guarded(fn -> sync_node(node_id) end)

    if result != :ok do
      next = min(delay * 2, @max_retry_interval)
      Process.send_after(self(), {:retry_description, node_id, next}, delay)
    end

    if result == {:error, :unreachable}, do: state, else: maybe_retry(result, state)
  end

  defp restart_later(state, node_id) do
    {delay, state} = next_restart_delay(state, node_id)

    Logger.warning(
      "NodeManager: services of #{inspect(node_id)} went down, starting them again in #{delay} ms"
    )

    broadcast({:node_services_stopped, node_id})
    Process.send_after(self(), {:restart_services, node_id}, delay)
    state
  end

  defp schedule_missing_check, do: Process.send_after(self(), :check_missing, retry_interval())

  # A node the client has just lost may come back by itself, so the first pause
  # passes before it is started here, and one that was started here is started
  # again only after a longer pause. Nodes that run well again, or that the
  # client was told to stop, are dropped from the list.
  defp start_missing(state) do
    now = System.monotonic_time(:millisecond)
    missing = MapSet.new(KnownNodes.missing())

    recent =
      state.missing
      |> Map.filter(fn {node_id, %{started_at: started_at}} ->
        node_id in missing or (started_at != nil and now < started_at + @stable_after)
      end)
      |> Map.new(fn {node_id, entry} ->
        {node_id, if(node_id in missing, do: entry, else: %{entry | due: nil})}
      end)

    Enum.reduce(missing, %{state | missing: recent}, fn node_id, state ->
      case state.missing[node_id] do
        nil ->
          pause = retry_interval()
          put_in(state.missing[node_id], %{pause: pause, due: now + pause, started_at: nil})

        # gone again since it was started here
        %{due: nil, pause: pause} ->
          put_in(state.missing[node_id].due, now + pause)

        %{due: due, pause: pause} when now >= due ->
          pause = min(pause * 2, @max_retry_interval)
          started = %{pause: pause, due: nil, started_at: now}
          start_again(node_id, pause, put_in(state.missing[node_id], started))

        _not_due ->
          state
      end
    end)
  end

  defp start_again(node_id, pause, state) do
    Logger.warning(
      "NodeManager: the client gave up on #{inspect(node_id)}, starting it again " <>
        "(not again within #{pause} ms)"
    )

    case KnownNodes.start_again(node_id) do
      :ok ->
        # its services are not started again while the client does not have the
        # node, and can be those of its previous description
        change_description(state, node_id, retry_interval())

      {:error, reason} ->
        Logger.warning("NodeManager: could not start #{inspect(node_id)}: #{inspect(reason)}")
        state
    end
  end

  # `Registry.lookup/2` still finds a process that stopped a moment ago (the
  # Registry unregisters asynchronously); `whereis_name/1` checks it is alive.
  defp client_node?(node_id) do
    Registry.whereis_name({SecantClient.Registry.NodeStatem, node_id}) != :undefined
  end

  # Doubles while the services keep going down, so a node whose services
  # cannot stay up is tried again and again without flooding the log.
  defp next_restart_delay(state, node_id) do
    now = System.monotonic_time(:millisecond)

    delay =
      case state.restarts[node_id] do
        {last, at} when now - at < last + @stable_after -> min(last * 2, @max_retry_interval)
        _ -> retry_interval()
      end

    {delay, put_in(state.restarts[node_id], {delay, now})}
  end

  defp retry_interval, do: Application.get_env(:secant_service, :node_retry_interval, 2_000)

  # The DOWN message carries the node_id as its tag, so no bookkeeping of
  # monitors is needed. Monitoring the same services twice would report them
  # down twice.
  defp monitor_services(node_id, pid) do
    {:monitors, monitors} = Process.info(self(), :monitors)

    if {:process, pid} not in monitors,
      do: :erlang.monitor(:process, pid, tag: {:services_down, node_id})
  end

  defp sync_all do
    Logger.info("Syncing nodes with database...")
    {node_states, unreachable} = fetch_node_states()
    unreachable = MapSet.union(unreachable, not_back_yet(node_states))

    results =
      node_states
      |> Map.values()
      |> Enum.filter(&described?/1)
      |> Enum.map(&ensure_services/1)

    # Stop services of nodes secant_client no longer knows about. Nodes whose
    # state machine did not answer in time are kept; they are still there.
    known = node_states |> Map.keys() |> MapSet.new() |> MapSet.union(unreachable)

    NodeSupervisor.list_node_id_services()
    |> Enum.reject(&MapSet.member?(known, &1))
    |> Enum.each(&drop_node/1)

    current = for {_id, s} <- node_states, described?(s), into: MapSet.new(), do: s.uuid
    live = MapSet.union(current, NodeSupervisor.running_uuids())

    results = [
      reactivate_live_sessions(live),
      close_ended_sessions(live, unreachable),
      recorded_or_retry(unreachable) | results
    ]

    if Enum.all?(results, &(&1 == :ok)), do: :ok, else: {:error, :incomplete}
  end

  # After a restart inside the client its nodes come back one after the other,
  # and those it gave up are started again (`start_missing/1`). Until then they
  # are nodes that do not answer, not nodes that are gone.
  defp not_back_yet(node_states) do
    for node_id <- SecantClient.NodeSupervisor.remembered(),
        not is_map_key(node_states, node_id),
        into: MapSet.new(),
        do: node_id
  end

  # A node that did not answer may have been described: without services it is
  # not recorded, and nothing else may trigger a sync once it answers.
  defp recorded_or_retry(unreachable) do
    if Enum.all?(unreachable, &NodeSupervisor.services_running?/1),
      do: :ok,
      else: {:error, :unreachable}
  end

  # A live session must be active, whatever moved it out (e.g. a second
  # instance of the app on the same database, whose Registry knows none of
  # this one's services).
  defp reactivate_live_sessions(live) do
    with {:ok, ended} <- SecNodes.ended_sec_nodes_among(MapSet.to_list(live)) do
      ended |> Enum.map(&reactivate/1) |> all_ok()
    end
  end

  # Archives the active records that are not live: no services run for them
  # and the client does not report them as current. The live set is taken
  # after (re)starting services, and this process is the only one that starts
  # them. Records of nodes whose state machine did not answer are left alone
  # until it does: their current uuid is unknown.
  defp close_ended_sessions(live, unreachable) do
    with {:ok, active} <- SecNodes.active_sec_nodes() do
      active
      |> Enum.reject(&(MapSet.member?(live, &1.uuid) or MapSet.member?(unreachable, address(&1))))
      |> Enum.map(&archive/1)
      |> all_ok()
    end
  end

  defp address(record), do: {String.to_charlist(record.host), record.port}

  defp all_ok(results) do
    Enum.find(results, :ok, &(&1 != :ok))
  end

  # Only nodes that completed a describe can be stored and served.
  defp described?(node_state) do
    node_state[:description] != nil and node_state[:uuid] != nil
  end

  @doc false
  # Makes sure the services of `node_state.node_id` run from the record of
  # `node_state.uuid`, (re)starting them if needed.
  def ensure_services(node_state) do
    node_id = node_state.node_id
    uuid = node_state.uuid

    case NodeSupervisor.running_uuid(node_id) do
      ^uuid ->
        :ok

      old_uuid ->
        with {:ok, node_db} <- ensure_record(node_state) do
          if NodeSupervisor.services_running?(node_id) do
            Logger.info(
              "Node #{inspect(node_id)} changed uuid #{inspect(old_uuid)} -> #{uuid}, restarting services"
            )

            NodeSupervisor.stop_node_services(node_id)
          end

          if old_uuid, do: archive_record(old_uuid)

          start_services(node_db)
        end
    end
  end

  defp ensure_record(node_state) do
    case SecNodes.get_sec_node(node_state.uuid) do
      {:ok, %SecNode{state: :active} = node_db} ->
        {:ok, node_db}

      {:ok, node_db} ->
        with :ok <- reactivate(node_db), do: SecNodes.get_sec_node(node_db.uuid)

      {:error, _not_found} ->
        transformed = DescribeMessageTransformer.transform(node_state)

        case SecNodes.upsert_sec_node(transformed) do
          {:ok, node} ->
            Logger.info(
              "Stored new node record for #{node_state.equipment_id} at #{node_state.host}:#{node_state.port}"
            )

            # reload with the modules, parameters and commands
            SecNodes.get_sec_node(node.uuid)

          {:error, error} ->
            Logger.error("Failed to store node #{inspect(node_state.node_id)}: #{inspect(error)}")
            {:error, error}
        end
    end
  end

  defp start_services(node_db) do
    case NodeSupervisor.start_child(node_db) do
      {:ok, pid} ->
        monitor_services(node_db.node_id, pid)
        broadcast({:node_services_ready, node_db.node_id, node_db.uuid})
        :ok

      {:error, reason} = error ->
        Logger.error(
          "Failed to start services for node #{inspect(node_db.node_id)}: #{inspect(reason)}"
        )

        error
    end
  end

  # The client no longer has the node. `uuid` is the session it last reported,
  # which has no services when they were down just then. Of a node the client had
  # given up neither may be known, only its address.
  defp drop_node(node_id, uuid \\ nil) do
    running = NodeSupervisor.running_uuid(node_id)

    if running do
      NodeSupervisor.stop_node_services(node_id)
      broadcast({:node_services_stopped, node_id})
    end

    broadcast({:node_closed, node_id})

    case [running, uuid] |> Enum.uniq() |> Enum.reject(&is_nil/1) do
      [] -> archive_records_at(node_id)
      uuids -> uuids |> Enum.map(&archive_record/1) |> all_ok()
    end
  end

  defp archive_records_at(node_id) do
    with {:ok, active} <- SecNodes.active_sec_nodes(),
         do: active |> Enum.filter(&(address(&1) == node_id)) |> Enum.map(&archive/1) |> all_ok()
  end

  # The client stopped the node and has it again. Its old session ends here and
  # not with the next description: the new one may never get that far.
  defp replace_session(node_id, uuid) do
    if uuid != nil and NodeSupervisor.running_uuid(node_id) == uuid do
      services = NodeSupervisor.get_services_pid(node_id)
      NodeSupervisor.stop_node_services(node_id)
      forget_services_down(node_id, services)
      broadcast({:node_services_stopped, node_id})
    end

    if uuid, do: archive_record(uuid)
    sync_node(node_id)
  end

  # Stopped on purpose while the client has the node: not to be taken for a
  # crash, after which they are started again.
  defp forget_services_down(node_id, pid) do
    receive do
      {{:services_down, ^node_id}, _ref, :process, ^pid, _reason} -> :ok
    after
      100 -> :ok
    end
  end

  ## Closing, in a task

  @close_concurrency 10

  defp close_clients(node_ids) do
    results =
      node_ids
      |> Enum.uniq()
      |> Task.async_stream(&{&1, close_client(&1)},
        max_concurrency: @close_concurrency,
        ordered: false,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, result} -> result end)

    %{
      closed: for({node_id, :closed} <- results, do: node_id),
      kept: for({node_id, :kept} <- results, do: node_id)
    }
  end

  # The node may have reconnected since the caller chose it. One that does not
  # answer is in the middle of a handshake.
  defp close_client(node_id) do
    case fetch_node_state(node_id) do
      {:ok, node_state} ->
        if closable?(node_state), do: stop_client(node_id, node_state.uuid), else: :kept

      :error ->
        if client_node?(node_id), do: :kept, else: stop_client(node_id, nil)
    end
  end

  defp stop_client(node_id, uuid) do
    try do
      SecantClient.NodeServices.stop(node_id)
    catch
      # it went down by itself at the same time
      :exit, _reason -> :ok
    end

    GenServer.call(__MODULE__, {:client_stopped, node_id, uuid}, :infinity)
    :closed
  catch
    # NodeManager went down: its next sync finds the node gone
    :exit, _reason -> :closed
  end

  defp archive_record(uuid) do
    case SecNodes.get_sec_node_state(uuid) do
      {:ok, %SecNode{state: :active} = node} -> archive(node)
      _ended_or_unknown -> :ok
    end
  end

  defp archive(node) do
    case SecNodes.archive_sec_node(node) do
      {:ok, _} ->
        Logger.info("NodeManager: archived node record #{node.uuid}")
        Finaliser.sweep_session(node.uuid)
        :ok

      {:error, error} ->
        Logger.warning("NodeManager: failed to archive node #{node.uuid}: #{inspect(error)}")
        {:error, error}
    end
  end

  # The client still reports this uuid, so the node is still recording into
  # this session: it must not stay archived (and later be cleaned up).
  defp reactivate(node_db) do
    Logger.warning(
      "NodeManager: session #{node_db.uuid} is #{node_db.state} but still live, reactivating"
    )

    case SecNodes.reactivate_sec_node(node_db) do
      {:ok, _} ->
        :ok

      {:error, error} ->
        Logger.warning("NodeManager: failed to reactivate #{node_db.uuid}: #{inspect(error)}")
        {:error, error}
    end
  end

  # A node state machine blocks while handshaking, don't let one node stall all others
  defp get_state_timeout do
    Application.get_env(:secant_service, :node_state_timeout, 5_000)
  end

  defp broadcast(message) do
    Phoenix.PubSub.broadcast(SecantService.PubSub, SecantService.Topics.node_services(), message)
  end

  # The states by node_id and the set of node_ids that did not answer, e.g. in a
  # handshake. One slow or dying state machine can neither block nor crash the
  # sync of all others. Unlike SecantClient.NodeSupervisor.get_active_nodes/0, it
  # asks them: what they answer comes after all they have received before.
  defp fetch_node_states do
    timeout = get_state_timeout()

    Registry.select(SecantClient.Registry.NodeStatem, [
      {{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}
    ])
    |> Task.async_stream(
      fn {node_id, pid} -> {node_id, get_state(pid)} end,
      max_concurrency: @state_concurrency,
      timeout: timeout + 200,
      on_timeout: :kill_task,
      zip_input_on_exit: true,
      ordered: false
    )
    |> Enum.reduce({%{}, MapSet.new()}, fn
      {:ok, {_node_id, {:ok, state}}}, {states, unreachable} ->
        {Map.put(states, state.node_id, state), unreachable}

      {:ok, {_node_id, :gone}}, acc ->
        acc

      {:ok, {node_id, :error}}, {states, unreachable} ->
        {states, MapSet.put(unreachable, node_id)}

      # cut off: it did not answer either
      {:exit, {{node_id, _pid}, _reason}}, {states, unreachable} ->
        {states, MapSet.put(unreachable, node_id)}
    end)
  end

  defp fetch_node_state(node_id) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, node_id) do
      [{pid, _}] ->
        case get_state(pid) do
          {:ok, state} -> {:ok, state}
          _ -> :error
        end

      [] ->
        :error
    end
  end

  # :gone when the state machine already exited (the Registry unregisters
  # asynchronously, so a just-stopped node can still be listed for a moment).
  defp get_state(pid) do
    case :gen_statem.call(pid, :get_state, get_state_timeout()) do
      {:ok, state} -> {:ok, state}
      _ -> :error
    end
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] ->
      :gone

    :exit, reason ->
      Logger.warning("NodeManager: could not get node state: #{inspect(reason)}")
      :error
  end
end
