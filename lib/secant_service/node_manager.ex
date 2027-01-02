defmodule SecantService.NodeManager do
  @moduledoc """
  Keeps the services of each node (`SecantService.NodeServices`) and the
  `SecNode` records in line with the SEC nodes that `secant_client` has.

  Invariant: the services of a described node run from the record with the uuid
  that the client has for it *now*. The client issues a new uuid with every new
  description; then the old session is archived and the services start from a new
  record.

  Only this process ends a session. Every sync compares the records with what
  runs:

    * an `:active` record without services, that the client does not report, is
      archived. `SecantService.Recording` therefore gives the client the nodes of
      all active sessions before the first sync, so those sessions continue;
    * a record that is not `:active`, but still reported by the client, is
      reactivated: a session that records must never be cleaned up or purged;
    * a node that does not answer is left as it is.

  A failed sync is repeated, services that went down while the client has the
  node are started again, and so is a node that the client gave up because its
  processes crashed too often: each with pauses that double up to a minute.

  Changes are announced on `SecantService.Topics.node_services/0`.
  """
  use GenServer
  require Logger

  alias SecantService.AcquisitionRecorder.Finaliser
  alias SecantService.ClientEvents
  alias SecantService.ClientNode
  alias SecantService.DescribeMessageTransformer
  alias SecantService.KnownNodes
  alias SecantService.NodeSupervisor
  alias SecantService.SecNodes
  alias SecantService.SecNodes.SecNode

  # Periodic safety-net sync; events (new node, description change) are the primary trigger
  @check_interval :timer.minutes(10)
  # asking is only waiting, and a node stuck in a handshake must not hold up others
  @state_concurrency 100
  @max_retry_interval :timer.minutes(1)
  # services that ran this long after a restart start over at the short delay
  @stable_after :timer.minutes(1)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Sync all nodes and wait until it is done."
  def sync_nodes!(timeout \\ 60_000) do
    GenServer.call(__MODULE__, :sync_nodes, timeout)
  end

  @doc """
  Closes those of the nodes that are still `closable?/1` when their turn comes:
  no more attempts to connect, services stopped, session archived. Returns at
  once; when all are done the caller is sent

      {:nodes_closed, %{closed: [node_id], kept: [node_id]}}

  A node that is gone already counts as closed.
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
    ClientEvents.subscribe([:description_change, :new_node])

    if Keyword.get(opts, :periodic_sync, true) do
      send(self(), :periodic_sync)
    end

    # services that outlived a previous NodeManager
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

  # Sent by the task that closes nodes. Discovery may have started the node again
  # since, as a new session.
  def handle_call({:client_stopped, node_id, uuid}, _from, state) do
    fun = if client_node?(node_id), do: &replace_session/2, else: &drop_node/2
    {:reply, :ok, attempt(fn -> fun.(node_id, uuid) end, state)}
  end

  @impl true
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

    # not a sync of all: that asks every node, quadratic for many new nodes
    {:noreply, attempt(fn -> sync_node(node_state.node_id) end, state)}
  end

  def handle_info({:description_change, _pubsub_topic, node_state}, state) do
    Logger.debug("Description change for node: #{node_state.equipment_id}")

    # The node may have moved on since this message. Its current state counts:
    # restarting from the message could end the session that is live.
    {:noreply, change_description(state, node_state.node_id, retry_interval())}
  end

  def handle_info({:retry_description, node_id, delay}, state) do
    # one the client gave up is synced when it is started again
    if client_node?(node_id),
      do: {:noreply, change_description(state, node_id, delay)},
      else: {:noreply, state}
  end

  # Services stopped on purpose are replaced already, or the client no longer has
  # the node.
  def handle_info({{:services_down, node_id}, _ref, :process, _pid, _reason}, state) do
    running = NodeSupervisor.get_services_pid(node_id)

    cond do
      # replaced by NodeManager, or restarted by the NodeSupervisor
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

  def handle_info(_msg, state) do
    {:noreply, state}
  end

  defp attempt(fun, state), do: maybe_retry(guarded(fun), state)

  # One full sync is enough, also for a failed description change: it compares
  # the uuids of all nodes.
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

  defp sync_node(node_id) do
    case fetch_node_state(node_id) do
      {:ok, current} -> if described?(current), do: ensure_services(current), else: :ok
      :error -> {:error, :unreachable}
    end
  end

  # A full sync is not enough for a node that does not answer: it leaves one with
  # services alone, even if they are of the previous description. But it is needed
  # if this failed after stopping them: nothing else archives their session then.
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
  # passes before it is started here.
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
        # its services may be of its previous description
        change_description(state, node_id, retry_interval())

      {:error, reason} ->
        Logger.warning("NodeManager: could not start #{inspect(node_id)}: #{inspect(reason)}")
        state
    end
  end

  # unlike `Registry.lookup/2`, `whereis_name/1` skips a process that just stopped
  defp client_node?(node_id) do
    Registry.whereis_name({SecantClient.Registry.NodeStatem, node_id}) != :undefined
  end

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

  # The DOWN message carries the node_id as its tag. A second monitor on the same
  # services would report them down twice.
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

  # After a restart inside the client its nodes come back one after the other.
  # Until then they count as not answering, not as gone.
  defp not_back_yet(node_states) do
    for node_id <- SecantClient.NodeSupervisor.remembered(),
        not is_map_key(node_states, node_id),
        into: MapSet.new(),
        do: node_id
  end

  # Without services a node is not recorded, and nothing else may trigger a sync
  # once it answers.
  defp recorded_or_retry(unreachable) do
    if Enum.all?(unreachable, &NodeSupervisor.services_running?/1),
      do: :ok,
      else: {:error, :unreachable}
  end

  # e.g. after a second instance of the app on the same database archived them
  defp reactivate_live_sessions(live) do
    with {:ok, ended} <- SecNodes.ended_sec_nodes_among(MapSet.to_list(live)) do
      ended |> Enum.map(&reactivate/1) |> all_ok()
    end
  end

  # `live` is taken after (re)starting services. Records of nodes that did not
  # answer are left alone: their current uuid is unknown.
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

  defp described?(node_state) do
    node_state[:description] != nil and node_state[:uuid] != nil
  end

  @doc false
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

  # `uuid` is the session the client last reported; its services may have been down.
  # Of a node the client had given up, only the address may be known.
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

  # The old session ends here, not with the next description: that may never come.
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

  # Stopped on purpose while the client has the node: not to be started again as
  # after a crash.
  defp forget_services_down(node_id, pid) do
    receive do
      {{:services_down, ^node_id}, _ref, :process, ^pid, _reason} -> :ok
    after
      100 -> :ok
    end
  end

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

  # The node may have reconnected meanwhile. One that runs but does not answer is
  # in a handshake.
  defp close_client(node_id) do
    case fetch_node_state(node_id) do
      {:ok, node_state} ->
        if closable?(node_state), do: stop_client(node_id, node_state.uuid), else: :kept

      :error ->
        if client_node?(node_id), do: :kept, else: stop_client(node_id, nil)
    end
  end

  # The client goes first: services that stop while it has the node are started again.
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
        Finaliser.sweep_soon()
        :ok

      {:error, error} ->
        Logger.warning("NodeManager: failed to archive node #{node.uuid}: #{inspect(error)}")
        {:error, error}
    end
  end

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

  # a node does not answer while it is in a handshake
  defp get_state_timeout do
    Application.get_env(:secant_service, :node_state_timeout, 5_000)
  end

  defp broadcast(message) do
    Phoenix.PubSub.broadcast(SecantService.PubSub, SecantService.Topics.node_services(), message)
  end

  # The states by node_id, and the node_ids that did not answer. Not
  # SecantClient.NodeSupervisor.get_active_nodes/0: only what the state machine
  # itself answers comes after all that it has received before.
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

  defp get_state(pid) do
    with {:error, reason} <- ClientNode.get_state(pid, get_state_timeout()) do
      Logger.warning("NodeManager: could not get node state: #{inspect(reason)}")
      :error
    end
  end
end
