defmodule SecantServiceWeb.SystemNav.Cache do
  @moduledoc """
  Shared ETS cache of each running node's live system-view tabs
  (`SecantServiceWeb.SystemNav.node_entries/4`).

  Maintains one entry per running node in a `:protected` ETS table with
  `read_concurrency: true`. Each node is refreshed asynchronously in its own
  task under `SecantService.TaskSupervisor` with a short timeout, so a slow
  node never delays other nodes or blocks callers:

    * on startup (for nodes already running);
    * on `{:node_services_ready, node_id, uuid}` (refreshes that node);
    * on `{:node_services_stopped, node_id}` (drops that node);
    * on `{:state_change, pubsub_topic, state}`, and `:new_node` alike (updates
      the connection in place);
    * on `{:system_definitions, _generation}` (rebuilds all running nodes);
    * on `:distributed_systems` (refreshes the nodes whose parts of
      distributed systems changed, see `SystemNav.rows/3`);
    * after a lost subscription to the client's PubSub (all running nodes), and
      a little later for a node that did not answer.

  Every change is broadcast on `SecantService.Topics.system_nav/0`.
  `SystemsLive.Show` reads the full tab bar from ETS synchronously in
  `mount/3` via `snapshot/1`, and only starts a per-node `start_async` via
  `fetch_node/2` for any running node that is not yet cached (or whose
  session uuid or definitions key changed).
  """
  use GenServer

  alias SecantService.ClientEvents
  alias SecantService.ClientNode
  alias SecantService.NodeSupervisor
  alias SecantService.NodeValues
  alias SecantService.Topics
  alias SecantServiceWeb.ClientSubscription
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems

  @table __MODULE__
  @read_timeout_ms 1_000
  @fetch_call_timeout_ms 1_500
  @client_pubsub_retry_ms 100
  @read_retry_ms 1_000

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Fingerprint of the currently active system definitions configuration.

  Entries in ETS are tagged with this key so changes to the definitions
  directory (`Systems.generation/0`) or application env (`:systems` /
  `:disabled_systems`, used in tests) immediately invalidate stale cache rows.
  """
  def config_key do
    {
      Systems.generation(),
      Application.get_env(:secant_service, :systems),
      Application.get_env(:secant_service, :disabled_systems, [])
    }
  end

  @doc """
  Reads the cached nav entries for all currently running nodes directly from
  ETS, returning `{found, missing}` where:

    * `found` is `%{node_id => {uuid, entries}}` for every running node whose
      cached row matches its current `uuid` and `config_key/0`;
    * `missing` is the list of running `node_id`s that do not yet have a fresh
      cache entry.

  ## Options

    * `:exclude` - a `node_id` to omit (typically the page's own node)
    * `:table` - ETS table name (defaults to `#{inspect(__MODULE__)}`)
    * `:list_running` - 0-arity function returning `[{node_id, uuid}]`
  """
  def snapshot(opts \\ []) do
    exclude = Keyword.get(opts, :exclude)
    table = Keyword.get(opts, :table, @table)
    list_running = Keyword.get(opts, :list_running, &list_running_nodes/0)
    key = config_key()

    running =
      list_running.()
      |> Enum.reject(fn {node_id, _uuid} -> node_id == exclude end)

    Enum.reduce(running, {%{}, []}, fn {node_id, uuid}, {found, missing} ->
      case lookup(table, node_id) do
        {:ok, {^uuid, ^key, entries}} ->
          {Map.put(found, node_id, {uuid, entries}), missing}

        _ ->
          {found, [node_id | missing]}
      end
    end)
  end

  @doc """
  Reads a single running node's fresh ETS row (`{:ok, {uuid, entries}}`),
  `:not_running` if its services are not running, `:cache_down` if the ETS
  table does not exist, or `:miss` if no fresh row is cached yet.
  """
  def get_node(node_id, opts \\ []) do
    table = Keyword.get(opts, :table, @table)
    running_uuid_fn = Keyword.get(opts, :running_uuid, &safe_running_uuid/1)
    key = config_key()

    case running_uuid_fn.(node_id) do
      nil ->
        :not_running

      uuid ->
        case lookup(table, node_id) do
          {:ok, {^uuid, ^key, entries}} -> {:ok, {uuid, entries}}
          :table_missing -> :cache_down
          _ -> :miss
        end
    end
  end

  @doc """
  Ensures `node_id` is read and cached under the current `config_key/0`,
  returning `{:ok, {uuid, entries}}` or `:error`.

  Concurrent calls for the same `node_id` and session share one in-flight
  task. Only falls back to a direct read when the cache server is not running
  (`:noproc`), never on a call timeout.
  """
  def fetch_node(node_id, server \\ __MODULE__, timeout \\ @fetch_call_timeout_ms) do
    GenServer.call(server, {:fetch, node_id}, timeout)
  catch
    :exit, {:noproc, _} ->
      read_node_with_timeout(node_id, @read_timeout_ms)

    :exit, _reason ->
      :error
  end

  @doc false
  def read_node(node_id) do
    case NodeValues.get_node_db(node_id) do
      {:ok, node} ->
        client_state =
          case ClientNode.last_state(node_id) do
            {:ok, state} -> state
            :error -> nil
          end

        address = Topics.node_address(node_id)
        connection = SystemNav.connection(client_state, node.uuid)
        parts = DistributedSystems.parts(DistributedSystems.list(), address)

        {:ok,
         {node.uuid,
          SystemNav.node_entries(address, node, Systems.views(node), connection, parts)}}

      _ ->
        :error
    end
  end

  defp read_node_with_timeout(node_id, timeout_ms) do
    task =
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
        read_node(node_id)
      end)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _} = ok} -> ok
      _ -> :error
    end
  catch
    :exit, _reason -> :error
  end

  defp lookup(table, node_id) do
    case :ets.lookup(table, node_id) do
      [{^node_id, uuid, key, entries}] -> {:ok, {uuid, key, entries}}
      [] -> :miss
    end
  rescue
    ArgumentError -> :table_missing
  end

  defp list_running_nodes do
    Registry.select(Registry.NodeServices, [{{:"$1", :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
  rescue
    ArgumentError -> []
  end

  defp safe_running_uuid(node_id) do
    NodeSupervisor.running_uuid(node_id)
  rescue
    ArgumentError -> nil
  end

  ## GenServer

  @impl true
  def init(opts) do
    # Trap exits so the loss of a subscription, as of the one to the
    # client's PubSub when NodeRuntime restarts, does not kill the cache;
    # the :EXIT message triggers re-subscription and reconciliation.
    Process.flag(:trap_exit, true)

    table = Keyword.get(opts, :table, @table)
    :ets.new(table, [:named_table, :set, :protected, read_concurrency: true])

    state = %{
      table: table,
      pubsub: Keyword.get(opts, :pubsub, SecantService.PubSub),
      client_pubsub: Keyword.get(opts, :client_pubsub, ClientEvents.pubsub()),
      task_supervisor: Keyword.get(opts, :task_supervisor, SecantService.TaskSupervisor),
      reader: Keyword.get(opts, :reader, &read_node/1),
      list_running: Keyword.get(opts, :list_running, &list_running_nodes/0),
      running_uuid: Keyword.get(opts, :running_uuid, &safe_running_uuid/1),
      read_timeout_ms: Keyword.get(opts, :read_timeout_ms, @read_timeout_ms),
      client_pubsub_retry_ms: Keyword.get(opts, :client_pubsub_retry_ms, @client_pubsub_retry_ms),
      read_retry_ms: Keyword.get(opts, :read_retry_ms, @read_retry_ms),
      in_flight: %{},
      refs: %{},
      hidden: DistributedSystems.hidden(DistributedSystems.list()),
      # to client_pubsub; if not, it is tried again soon
      subscribed?: false
    }

    if Keyword.get(opts, :subscribe?, true) do
      Phoenix.PubSub.subscribe(state.pubsub, Topics.node_services())
      Phoenix.PubSub.subscribe(state.pubsub, Topics.system_definitions())
      Phoenix.PubSub.subscribe(state.pubsub, Topics.distributed_systems())
    end

    state =
      if Keyword.get(opts, :subscribe?, true),
        do: subscribe_client_pubsub(state),
        else: state

    {:ok, state, {:continue, :warm}}
  end

  @impl true
  def handle_continue(:warm, state) do
    broadcast_reset(state)
    {:noreply, refresh_all_running(state)}
  end

  @impl true
  def handle_call({:fetch, node_id}, from, state) do
    case state.running_uuid.(node_id) do
      nil ->
        :ets.delete(state.table, node_id)
        {:reply, :error, state}

      running_uuid ->
        fetch_running(state, node_id, running_uuid, config_key(), from)
    end
  end

  defp fetch_running(state, node_id, running_uuid, key, from) do
    case lookup(state.table, node_id) do
      {:ok, {^running_uuid, ^key, entries}} ->
        {:reply, {:ok, {running_uuid, entries}}, state}

      _ ->
        {:noreply, join_or_start_refresh(state, node_id, running_uuid, key, from)}
    end
  end

  defp join_or_start_refresh(state, node_id, running_uuid, key, from) do
    case Map.get(state.in_flight, node_id) do
      %{config_key: ^key, uuid: ^running_uuid} = job ->
        in_flight = Map.put(state.in_flight, node_id, %{job | waiters: [from | job.waiters]})
        %{state | in_flight: in_flight}

      _ ->
        start_refresh(state, node_id, running_uuid, [from])
    end
  end

  @impl true
  def handle_info({:node_services_ready, node_id, uuid}, state) do
    {:noreply, start_refresh(state, node_id, uuid, [])}
  end

  def handle_info({:node_services_stopped, node_id}, state) do
    state = cancel_in_flight(state, node_id, :error)
    :ets.delete(state.table, node_id)
    broadcast_removed(state, node_id)
    {:noreply, state}
  end

  def handle_info({:system_definitions, _generation}, state) do
    {:noreply, refresh_all_running(state)}
  end

  def handle_info(:distributed_systems, state) do
    hidden = DistributedSystems.hidden(DistributedSystems.list())
    changed = MapSet.symmetric_difference(hidden, state.hidden)
    addresses = MapSet.new(changed, &elem(&1, 0))

    state =
      for {node_id, uuid} <- state.list_running.(),
          MapSet.member?(addresses, Topics.node_address(node_id)),
          reduce: %{state | hidden: hidden},
          do: (acc -> start_refresh(acc, node_id, uuid, []))

    {:noreply, state}
  end

  # a client process that was started again announces the node as new
  def handle_info({event, pubsub_topic, %{} = client_state}, state)
      when event in [:state_change, :new_node] do
    case Topics.parse_node_address(pubsub_topic) do
      {:ok, node_id} ->
        {:noreply, apply_state_change(state, node_id, client_state)}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info(:subscribe_client_pubsub, state) do
    state = subscribe_client_pubsub(state)
    {:noreply, if(state.subscribed?, do: refresh_all_running(state), else: state)}
  end

  def handle_info({:read_again, node_id}, state) do
    uuid = state.running_uuid.(node_id)

    if uuid == nil or is_map_key(state.in_flight, node_id),
      do: {:noreply, state},
      else: {:noreply, start_refresh(state, node_id, uuid, [])}
  end

  def handle_info({:refresh_timeout, node_id, ref}, state) do
    case Map.get(state.in_flight, node_id) do
      %{ref: ^ref} ->
        read_again_later(state, node_id)
        {:noreply, cancel_in_flight(state, node_id, :error)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({ref, result}, state) when is_reference(ref) do
    case Map.pop(state.refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {node_id, refs} ->
        Process.demonitor(ref, [:flush])
        {job, in_flight} = Map.pop(state.in_flight, node_id)
        if job, do: Process.cancel_timer(job.timer)
        state = %{state | refs: refs, in_flight: in_flight}
        {:noreply, finish_refresh(state, node_id, job, result)}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {node_id, refs} ->
        {job, in_flight} = Map.pop(state.in_flight, node_id)

        if job do
          Process.cancel_timer(job.timer)
          reply_all(job.waiters, :error)
        end

        {:noreply, %{state | refs: refs, in_flight: in_flight}}
    end
  end

  # From the part of a PubSub that held the subscriptions of this process
  def handle_info({:EXIT, _pid, _reason}, state) do
    cond do
      # it starts again with new subscriptions, and reads everything
      ClientSubscription.lost?(state.pubsub) ->
        {:stop, {:shutdown, :subscriptions_lost}, state}

      state.subscribed? and ClientSubscription.lost?(state.client_pubsub) ->
        ClientSubscription.retry(client_pubsub_opts(state))
        {:noreply, %{state | subscribed?: false}}

      true ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  ## Internals

  defp subscribe_client_pubsub(state) do
    subscribed? =
      ClientSubscription.subscribe([:new_node, :state_change], client_pubsub_opts(state))

    %{state | subscribed?: subscribed?}
  end

  defp client_pubsub_opts(state),
    do: [pubsub: state.client_pubsub, retry_ms: state.client_pubsub_retry_ms]

  defp refresh_all_running(state) do
    running = state.list_running.()
    running_ids = MapSet.new(running, &elem(&1, 0))

    # Drop ETS rows and cancel jobs for nodes whose services are no longer running,
    # notifying mounted views so they never keep stale tabs after a runtime restart.
    stale_ids =
      state.table
      |> :ets.tab2list()
      |> Enum.map(&elem(&1, 0))
      |> Enum.concat(Map.keys(state.in_flight))
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(running_ids, &1))

    state =
      Enum.reduce(stale_ids, state, fn node_id, acc ->
        acc = cancel_in_flight(acc, node_id, :error)
        :ets.delete(acc.table, node_id)
        broadcast_removed(acc, node_id)
        acc
      end)

    Enum.reduce(running, state, fn {node_id, uuid}, acc ->
      start_refresh(acc, node_id, uuid, [])
    end)
  end

  defp start_refresh(state, node_id, expected_uuid, extra_waiters) do
    {carried_waiters, state} = pop_and_terminate_in_flight(state, node_id)
    waiters = extra_waiters ++ carried_waiters
    key = config_key()
    reader = state.reader

    case start_reader_task(state.task_supervisor, fn -> reader.(node_id) end) do
      {:ok, task} ->
        timer =
          Process.send_after(self(), {:refresh_timeout, node_id, task.ref}, state.read_timeout_ms)

        job = %{
          ref: task.ref,
          pid: task.pid,
          timer: timer,
          uuid: expected_uuid,
          config_key: key,
          waiters: waiters,
          pending_state: nil
        }

        %{
          state
          | in_flight: Map.put(state.in_flight, node_id, job),
            refs: Map.put(state.refs, task.ref, node_id)
        }

      :error ->
        reply_all(waiters, :error)
        state
    end
  end

  defp start_reader_task(supervisor, fun) do
    {:ok, Task.Supervisor.async_nolink(supervisor, fun)}
  catch
    :exit, _reason -> :error
  end

  defp terminate_reader_task(supervisor, pid) do
    Task.Supervisor.terminate_child(supervisor, pid)
  catch
    :exit, _reason -> :ok
  end

  defp pop_and_terminate_in_flight(state, node_id) do
    case Map.pop(state.in_flight, node_id) do
      {nil, _in_flight} ->
        {[], state}

      {job, in_flight} ->
        Process.demonitor(job.ref, [:flush])
        Process.cancel_timer(job.timer)
        terminate_reader_task(state.task_supervisor, job.pid)
        {job.waiters, %{state | in_flight: in_flight, refs: Map.delete(state.refs, job.ref)}}
    end
  end

  defp cancel_in_flight(state, node_id, reply) do
    {waiters, state} = pop_and_terminate_in_flight(state, node_id)
    reply_all(waiters, reply)
    state
  end

  defp finish_refresh(state, _node_id, nil, _result), do: state

  defp finish_refresh(state, node_id, job, {:ok, {uuid, entries}}) do
    current_uuid = state.running_uuid.(node_id)
    current_key = config_key()

    cond do
      current_uuid == nil ->
        :ets.delete(state.table, node_id)
        reply_all(job.waiters, :error)
        state

      current_uuid == uuid and job.config_key == current_key ->
        entries = apply_pending_state(entries, uuid, job.pending_state)
        :ets.insert(state.table, {node_id, uuid, job.config_key, entries})
        broadcast_updated(state, node_id, job.config_key, {uuid, entries})
        reply_all(job.waiters, {:ok, {uuid, entries}})
        state

      true ->
        # The session restarted or definitions changed while this read ran;
        # discard the stale result (the newer lifecycle/definitions event
        # owns the fresh refresh).
        reply_all(job.waiters, :error)
        state
    end
  end

  defp finish_refresh(state, node_id, job, _error) do
    if state.running_uuid.(node_id) == nil,
      do: :ets.delete(state.table, node_id),
      else: read_again_later(state, node_id)

    reply_all(job.waiters, :error)
    state
  end

  # The node's services are busy or just restarting, and nothing else says when
  # they can be read.
  defp read_again_later(state, node_id),
    do: Process.send_after(self(), {:read_again, node_id}, state.read_retry_ms)

  defp apply_pending_state(entries, _uuid, nil), do: entries

  defp apply_pending_state(entries, uuid, client_state),
    do: SystemNav.put_connection(entries, SystemNav.connection(client_state, uuid))

  defp apply_state_change(state, node_id, client_state) do
    state =
      case Map.get(state.in_flight, node_id) do
        nil ->
          state

        job ->
          %{
            state
            | in_flight: Map.put(state.in_flight, node_id, %{job | pending_state: client_state})
          }
      end

    case lookup(state.table, node_id) do
      {:ok, {uuid, key, entries}} ->
        connection = SystemNav.connection(client_state, uuid)
        updated = SystemNav.put_connection(entries, connection)

        if updated != entries do
          :ets.insert(state.table, {node_id, uuid, key, updated})
          broadcast_updated(state, node_id, key, {uuid, updated})
        end

      _ ->
        :ok
    end

    state
  end

  defp broadcast_updated(state, node_id, key, nav) do
    Phoenix.PubSub.broadcast(
      state.pubsub,
      Topics.system_nav(),
      {:system_nav_updated, node_id, key, nav}
    )
  end

  defp broadcast_removed(state, node_id) do
    Phoenix.PubSub.broadcast(state.pubsub, Topics.system_nav(), {:system_nav_removed, node_id})
  end

  defp broadcast_reset(state) do
    Phoenix.PubSub.broadcast(state.pubsub, Topics.system_nav(), :system_nav_reset)
  end

  defp reply_all(waiters, reply) do
    Enum.each(waiters, &GenServer.reply(&1, reply))
  end
end
