defmodule SecantService.AcquisitionRecorder.Finaliser do
  @max_concurrency 2
  @store_budget 600_000
  @initial_sweep_delay 5_000
  @default_sweep_interval :timer.minutes(5)
  @stale_pending_seconds 30
  @retry_delay 10_000

  @moduledoc """
  Database-only worker that joins stored `AcquisitionChannelChunk` rows into
  `AcquisitionChannelData`, marks the `AcquisitionCycle` `:done`, broadcasts
  the update, and deletes the chunks.

  Runs outside `SecantService.NodeRuntime` (directly under the application
  supervisor) using `SecantService.TaskSupervisor`, so slow joins of large
  acquisitions never block live polling on any controller, and in-progress
  joins survive node disconnects and recorder restarts.

  In addition to explicit handoffs from `SecantService.AcquisitionRecorder.Incremental`,
  a startup and periodic sweep (plus `sweep_session/1` when a session is
  archived) finds any orphaned cycles with unjoined chunks — for example left
  behind by a service restart during a run — and finalises them as well.

  While another copy of the service records, or may do so
  (`SecantService.RecordingLock.confirmed?/0`), nothing is swept: that copy may
  be working on the same cycles.

  A cycle is not orphaned, and the sweep skips it, while

    * a recorder polls it (registered in `Registry.AcquisitionPolling`);
    * its session is `:active` but has no running services: they are about to
      start and carry the cycle on, or `SecantService.NodeManager` archives
      the session, which sweeps it;
    * the services run, unless the cycle has been `:pending` for
      #{@stale_pending_seconds} s and the controller's recorder has read its
      unfinished cycles (`recorder_ready?/2`) without taking this one up.
  """
  use GenServer
  require Logger

  alias SecantService.Acquisition
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.Common
  alias SecantService.NodeSupervisor
  alias SecantService.RecordingLock
  alias SecantService.SecNodes

  # -- client API ----------------------------------------------------------------

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Queue `cycle_id` for finalisation. Deduplicated while queued or running.

  Options:
    * `:channels` - pre-resolved recordable channels of the cycle's controller;
      when omitted, loaded from the cycle's stored `SecNode` description.
  """
  def enqueue(cycle_id, opts \\ []) when is_binary(cycle_id) do
    GenServer.cast(__MODULE__, {:enqueue, cycle_id, opts})
  end

  @doc """
  Scan Postgres for orphaned cycles needing finalisation or chunk cleanup and
  queue them. Returns the list of queued cycle ids.
  """
  def sweep(timeout \\ 30_000) do
    GenServer.call(__MODULE__, :sweep, timeout)
  end

  @doc """
  Scan Postgres for cycles of an ended/archived session that still have
  unjoined chunks (or pending incremental state) and queue them. No-op when
  the finaliser is not running.
  """
  def sweep_session(sec_node_id, timeout \\ 15_000) when is_binary(sec_node_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:sweep_session, sec_node_id}, timeout)
    else
      []
    end
  end

  @doc "Whether no finalisation jobs are running, queued, or awaiting retry."
  def idle? do
    GenServer.call(__MODULE__, :idle?)
  end

  @doc "Whether a live incremental recorder is currently polling `cycle_id`."
  def polled?(cycle_id), do: registered?(cycle_id)

  @doc """
  Whether the recorder of a controller runs and has read the unfinished cycles
  of the session. Until then it may still take any of them up.
  """
  def recorder_ready?(uuid, controller), do: registered?({:ready, uuid, controller})

  defp registered?(key) do
    case Process.whereis(Registry.AcquisitionPolling) do
      nil -> false
      _pid -> Registry.lookup(Registry.AcquisitionPolling, key) != []
    end
  end

  # -- GenServer callbacks -------------------------------------------------------

  @impl true
  def init(opts) do
    sweep_interval =
      Keyword.get(
        opts,
        :sweep_interval,
        Application.get_env(
          :secant_service,
          :acquisition_finaliser_sweep_interval,
          @default_sweep_interval
        )
      )

    max_concurrency = Keyword.get(opts, :max_concurrency, @max_concurrency)

    if is_integer(sweep_interval) and sweep_interval > 0 do
      Process.send_after(self(), :sweep, @initial_sweep_delay)
    end

    {:ok,
     %{
       running: %{},
       queued: [],
       queued_opts: %{},
       retry_timers: %{},
       max_concurrency: max_concurrency,
       sweep_interval: sweep_interval
     }}
  end

  @impl true
  def handle_cast({:enqueue, cycle_id, opts}, state) do
    {:noreply, state |> add_to_queue(cycle_id, opts) |> dispatch()}
  end

  @impl true
  def handle_call(:idle?, _from, state) do
    idle? =
      map_size(state.running) == 0 and state.queued == [] and map_size(state.retry_timers) == 0

    {:reply, idle?, state}
  end

  def handle_call(:sweep, _from, state) do
    {ids, state} = do_sweep(state, [])
    {:reply, ids, dispatch(state)}
  end

  def handle_call({:sweep_session, sec_node_id}, _from, state) do
    {ids, state} = do_sweep(state, sec_node_id: sec_node_id)
    {:reply, ids, dispatch(state)}
  end

  @impl true
  def handle_info(:sweep, state) do
    {_ids, state} = do_sweep(state, [])

    if is_integer(state.sweep_interval) and state.sweep_interval > 0 do
      Process.send_after(self(), :sweep, state.sweep_interval)
    end

    {:noreply, dispatch(state)}
  end

  def handle_info({:retry, cycle_id, opts}, state) do
    state = %{state | retry_timers: Map.delete(state.retry_timers, cycle_id)}
    {:noreply, state |> add_to_queue(cycle_id, opts) |> dispatch()}
  end

  def handle_info({ref, result}, state) when is_reference(ref) do
    case pop_running(state, ref) do
      nil ->
        {:noreply, state}

      {{cycle_id, opts}, state} ->
        Process.demonitor(ref, [:flush])
        state = handle_result(state, cycle_id, opts, result)
        {:noreply, dispatch(state)}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case pop_running(state, ref) do
      nil ->
        {:noreply, state}

      {{cycle_id, opts}, state} ->
        Logger.error("Finalising acquisition cycle #{cycle_id} crashed: #{inspect(reason)}")
        state = schedule_retry(state, cycle_id, opts)
        {:noreply, dispatch(state)}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # -- queue & dispatch ----------------------------------------------------------

  defp add_to_queue(state, cycle_id, opts) do
    cond do
      running?(state, cycle_id) ->
        state

      Map.has_key?(state.queued_opts, cycle_id) ->
        merged = Keyword.merge(state.queued_opts[cycle_id], opts)
        %{state | queued_opts: Map.put(state.queued_opts, cycle_id, merged)}

      true ->
        state = cancel_retry(state, cycle_id)

        %{
          state
          | queued: state.queued ++ [cycle_id],
            queued_opts: Map.put(state.queued_opts, cycle_id, opts)
        }
    end
  end

  defp dispatch(%{queued: []} = state), do: state

  defp dispatch(%{running: running, max_concurrency: max} = state)
       when map_size(running) >= max,
       do: state

  defp dispatch(%{queued: [cycle_id | rest]} = state) do
    {opts, queued_opts} = Map.pop(state.queued_opts, cycle_id, [])

    task =
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
        finalise_cycle(cycle_id, opts)
      end)

    state = %{
      state
      | queued: rest,
        queued_opts: queued_opts,
        running: Map.put(state.running, task.ref, {cycle_id, opts})
    }

    dispatch(state)
  end

  defp running?(state, cycle_id) do
    Enum.any?(state.running, fn {_ref, {id, _opts}} -> id == cycle_id end)
  end

  defp pop_running(state, ref) do
    case Map.pop(state.running, ref) do
      {nil, _} -> nil
      {entry, running} -> {entry, %{state | running: running}}
    end
  end

  defp handle_result(state, _cycle_id, _opts, :ok), do: state

  defp handle_result(state, cycle_id, opts, {:retry, _reason}) do
    schedule_retry(state, cycle_id, opts)
  end

  defp schedule_retry(state, cycle_id, opts) do
    state = cancel_retry(state, cycle_id)
    ref = Process.send_after(self(), {:retry, cycle_id, opts}, @retry_delay)
    %{state | retry_timers: Map.put(state.retry_timers, cycle_id, ref)}
  end

  defp cancel_retry(state, cycle_id) do
    case Map.pop(state.retry_timers, cycle_id) do
      {nil, _} ->
        state

      {ref, timers} ->
        Process.cancel_timer(ref)
        %{state | retry_timers: timers}
    end
  end

  # -- sweeping orphaned cycles --------------------------------------------------

  defp do_sweep(state, query_opts) do
    if RecordingLock.confirmed?(), do: sweep_orphans(state, query_opts), else: {[], state}
  end

  defp sweep_orphans(state, query_opts) do
    case SecNodes.cycles_needing_finalisation(query_opts) do
      {:ok, candidates} ->
        now = DateTime.utc_now()
        running_uuids = running_session_uuids()
        ids = for c <- candidates, sweepable?(c, running_uuids, now), do: c.id

        state = Enum.reduce(ids, state, fn id, acc -> add_to_queue(acc, id, []) end)
        {ids, state}

      {:error, error} ->
        Logger.warning(
          "Could not sweep acquisition cycles for finalisation: #{inspect(error, limit: 5)}"
        )

        {[], state}
    end
  end

  defp running_session_uuids do
    if Process.whereis(Registry.NodeServices),
      do: NodeSupervisor.running_uuids(),
      else: MapSet.new()
  end

  defp sweepable?(%{state: :done}, _running_uuids, _now), do: true

  defp sweepable?(
         %{id: id, sec_node_id: uuid} = cycle,
         running_uuids,
         now
       ) do
    left? =
      if MapSet.member?(running_uuids, uuid),
        do: left_pending?(cycle, now),
        else: cycle.session_state != :active

    # Last: a recorder registers the cycles it takes up before it says that it
    # has read them all
    left? and not polled?(id)
  end

  defp left_pending?(%{state: :pending, updated_at: %{} = updated_at} = cycle, now) do
    DateTime.diff(now, updated_at, :second) >= @stale_pending_seconds and
      recorder_ready?(cycle.sec_node_id, cycle.controller)
  end

  defp left_pending?(_cycle, _now), do: false

  # -- finalisation logic (runs inside Task.Supervisor task) ---------------------

  @doc false
  def finalise_cycle(cycle_id, opts \\ []) do
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :budget, @store_budget)

    case Common.retrying(
           fn -> SecNodes.get_acquisition_cycle(cycle_id, not_found_error?: false) end,
           deadline,
           "read acquisition cycle #{cycle_id}"
         ) do
      {:ok, nil} ->
        :ok

      {:ok, %{state: :done}} ->
        delete_chunks(cycle_id, deadline)
        :ok

      {:ok, cycle} ->
        finalise_loaded(cycle, opts, deadline)

      :error ->
        {:retry, :read_cycle_failed}
    end
  end

  defp finalise_loaded(cycle, opts, deadline) do
    with {:ok, channels} <- resolve_channels(cycle, opts, deadline),
         {:ok, chunks} <-
           Common.retrying(
             fn -> SecNodes.acquisition_chunks(cycle.id) end,
             deadline,
             "read the chunks of cycle #{cycle.id}"
           ) do
      store_and_finish(cycle, channels, chunks, deadline)
    else
      :error -> {:retry, :db_unavailable}
    end
  end

  defp resolve_channels(cycle, opts, deadline) do
    case Keyword.fetch(opts, :channels) do
      {:ok, channels} when is_list(channels) -> {:ok, channels}
      _ -> resolve_channels_from_db(cycle, deadline)
    end
  end

  defp resolve_channels_from_db(cycle, deadline) do
    case Common.retrying(
           fn -> SecNodes.get_sec_node(cycle.sec_node_id, not_found_error?: false) end,
           deadline,
           "read node #{cycle.sec_node_id} for cycle #{cycle.id}"
         ) do
      {:ok, %{modules: modules}} when is_list(modules) ->
        {:ok, controller_channels(modules, cycle.controller)}

      {:ok, _} ->
        {:ok, []}

      :error ->
        :error
    end
  end

  defp controller_channels(modules, controller) do
    modules
    |> Acquisition.recordable_controllers()
    |> Enum.find_value([], fn
      {%{name: ^controller}, chs} -> chs
      _ -> nil
    end)
  end

  defp store_and_finish(cycle, channels, chunks, deadline) do
    acquisition =
      cycle.acquisition || chunks |> Enum.map(& &1.acquisition) |> Enum.min(fn -> nil end)

    by_role =
      chunks |> Enum.filter(&(&1.acquisition == acquisition)) |> Enum.group_by(& &1.role)

    # every channel keeps all of its samples: channels need not have the same
    # number of them (some get a sample only for some records)
    lens =
      for {_role, [first | _] = cs} <- by_role,
          do: Enum.drop(first.len, -1) ++ [Decode.joined_end(cs)]

    stride = Common.common_stride(lens)

    stored =
      for channel <- channels,
          Map.has_key?(by_role, channel.role),
          data = join_channel(cycle.id, channel, acquisition, deadline),
          data != nil,
          row = Common.channel_row(cycle.id, channel, data, stride),
          :ok == Common.store_row(row, deadline),
          do: {channel, row}

    summary =
      Common.summary(channels, stored, cycle.complete) |> Map.put(:acquisition, acquisition)

    done_row =
      Map.merge(
        %{
          id: cycle.id,
          sec_node_id: cycle.sec_node_id,
          controller: cycle.controller,
          started_at: cycle.started_at,
          ended_at: cycle.ended_at,
          end_status_code: cycle.end_status_code,
          end_status_text: cycle.end_status_text,
          state: :done,
          catch_up: false
        },
        summary
      )

    done = fn -> SecNodes.record_acquisition_cycle(done_row) end

    case Common.retrying(done, deadline, "finish cycle #{cycle.id}") do
      {:ok, _} ->
        Common.broadcast(cycle.sec_node_id, cycle.id)

        if length(stored) == map_size(by_role) do
          delete_chunks(cycle.id, deadline)
        end

        :ok

      :error ->
        {:retry, :write_done_failed}
    end
  end

  defp join_channel(cycle_id, channel, acquisition, deadline) do
    read = fn ->
      SecNodes.acquisition_chunks(cycle_id,
        query: [filter: [role: channel.role, acquisition: acquisition]],
        load: [:data]
      )
    end

    case Common.retrying(read, deadline, "read #{channel.role} of cycle #{cycle_id}") do
      {:ok, chunks} -> Decode.join(chunks)
      :error -> nil
    end
  end

  defp delete_chunks(cycle_id, deadline) do
    delete = fn ->
      case SecNodes.delete_acquisition_chunks(cycle_id) do
        :ok -> {:ok, :deleted}
        error -> error
      end
    end

    Common.retrying(delete, deadline, "delete the chunks of cycle #{cycle_id}")
  end
end
