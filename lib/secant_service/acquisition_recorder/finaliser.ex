defmodule SecantService.AcquisitionRecorder.Finaliser do
  @max_concurrency 2
  @store_budget 600_000
  @initial_sweep_delay 5_000
  @default_sweep_interval :timer.minutes(5)
  @stale_pending_seconds 30
  @retry_delay 10_000
  @max_retry_delay :timer.minutes(30)

  @moduledoc """
  Database-only worker that joins stored `AcquisitionChannelChunk` rows into
  `AcquisitionChannelData`, marks the `AcquisitionCycle` `:done`, broadcasts
  the update, and deletes the chunks.

  A cycle is done only once every channel that has chunks is stored, and only
  chunks whose samples are stored are deleted. If a channel can't be read, joined
  or stored, the cycle stays as it is and is tried again, after
  #{div(@retry_delay, 1000)} s and then ever longer, up to #{div(@max_retry_delay, 60_000)} min. Chunks that can't
  be joined to the first ones of their channel, and those of a channel the
  session's description does not have, don't hold up their cycle: they are
  kept.

  Chunks found on a done cycle are treated the same: they are stored if they
  hold more than what is stored, then deleted.

  A cycle is not orphaned, and the sweep skips it, while

    * it waits to be tried again;
    * a recorder polls it (see `claim/1`);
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

  @doc """
  Gives a cycle to the calling process: a recorder for as long as it polls it, or
  the job that finalises it. Only that process may write the cycle and its
  chunks, until it calls `release/1` or ends. False if another process has it.
  """
  def claim(cycle_id) do
    Process.whereis(Registry.AcquisitionPolling) == nil or
      match?({:ok, _}, Registry.register(Registry.AcquisitionPolling, cycle_id, nil))
  end

  @doc "Ends a `claim/1`."
  def release(cycle_id) do
    if Process.whereis(Registry.AcquisitionPolling),
      do: Registry.unregister(Registry.AcquisitionPolling, cycle_id)

    :ok
  end

  @doc "Whether a process has claimed the cycle."
  def claimed?(cycle_id), do: registered?(cycle_id)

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
       # cycle id => opts: handed over while a job for it was running
       again: %{},
       retry_timers: %{},
       # cycle id => how often it failed in a row
       failures: %{},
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
        state = state |> handle_result(cycle_id, opts, result) |> run_again(cycle_id)
        {:noreply, dispatch(state)}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case pop_running(state, ref) do
      nil ->
        {:noreply, state}

      {{cycle_id, opts}, state} ->
        Logger.error("Finalising acquisition cycle #{cycle_id} crashed: #{inspect(reason)}")
        state = state |> schedule_retry(cycle_id, opts) |> run_again(cycle_id)
        {:noreply, dispatch(state)}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # -- queue & dispatch ----------------------------------------------------------

  defp add_to_queue(state, cycle_id, opts) do
    cond do
      running?(state, cycle_id) ->
        %{state | again: Map.put(state.again, cycle_id, opts)}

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

  # The job may have read the cycle before it was handed over.
  defp run_again(state, cycle_id) do
    case Map.pop(state.again, cycle_id) do
      {nil, _again} -> state
      {opts, again} -> add_to_queue(%{state | again: again}, cycle_id, opts)
    end
  end

  defp handle_result(state, cycle_id, _opts, :ok),
    do: %{state | failures: Map.delete(state.failures, cycle_id)}

  defp handle_result(state, cycle_id, opts, {:retry, _reason}) do
    schedule_retry(state, cycle_id, opts)
  end

  defp schedule_retry(state, cycle_id, opts) do
    state = cancel_retry(state, cycle_id)
    failures = Map.get(state.failures, cycle_id, 0)
    ref = Process.send_after(self(), {:retry, cycle_id, opts}, retry_delay(failures))

    %{
      state
      | retry_timers: Map.put(state.retry_timers, cycle_id, ref),
        failures: Map.put(state.failures, cycle_id, failures + 1)
    }
  end

  # the exponent is capped: a cycle may fail for as long as the service runs
  defp retry_delay(failures),
    do: min(@retry_delay * Integer.pow(2, min(failures, 10)), @max_retry_delay)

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
    case SecNodes.cycles_needing_finalisation(query_opts) do
      {:ok, candidates} ->
        now = DateTime.utc_now()
        running_uuids = running_session_uuids()

        ids =
          for c <- candidates,
              not Map.has_key?(state.retry_timers, c.id),
              sweepable?(c, running_uuids, now),
              do: c.id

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

  defp sweepable?(%{state: :done, id: id}, _running_uuids, _now), do: not claimed?(id)

  defp sweepable?(
         %{id: id, sec_node_id: uuid} = cycle,
         running_uuids,
         now
       ) do
    left? =
      if MapSet.member?(running_uuids, uuid),
        do: left_pending?(cycle, now),
        else: cycle.session_state != :active

    # Last: a recorder claims the cycle it takes up before it says that it has
    # read them all
    left? and not claimed?(id)
  end

  defp left_pending?(%{state: :pending, updated_at: %{} = updated_at} = cycle, now) do
    DateTime.diff(now, updated_at, :second) >= @stale_pending_seconds and
      recorder_ready?(cycle.sec_node_id, cycle.controller)
  end

  defp left_pending?(_cycle, _now), do: false

  # -- finalisation logic (runs inside Task.Supervisor task) ---------------------

  @doc false
  # A recorder that was restarted may have taken the cycle up again: it hands it
  # over when it is done.
  def finalise_cycle(cycle_id, opts \\ []) do
    if claim(cycle_id) do
      try do
        read_and_finalise(cycle_id, opts)
      after
        release(cycle_id)
      end
    else
      :ok
    end
  end

  defp read_and_finalise(cycle_id, opts) do
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :budget, @store_budget)

    case Common.retrying(
           fn -> SecNodes.get_acquisition_cycle(cycle_id, not_found_error?: false) end,
           deadline,
           "read acquisition cycle #{cycle_id}"
         ) do
      {:ok, nil} ->
        :ok

      {:ok, cycle} ->
        finalise_loaded(cycle, opts, deadline)

      :error ->
        {:retry, :read_cycle_failed}
    end
  end

  defp finalise_loaded(cycle, opts, deadline) do
    with {:ok, chunks} <-
           Common.retrying(
             fn -> SecNodes.acquisition_chunks(cycle.id) end,
             deadline,
             "read the chunks of cycle #{cycle.id}"
           ),
         {:ok, already} <- already_stored(cycle, deadline),
         {:ok, channels} <- resolve_channels(cycle, opts, deadline) do
      store_and_finish(cycle, channels, chunks, already, deadline)
    else
      :error -> {:retry, :db_unavailable}
    end
  end

  # The rows of the channels a done cycle has, by role. An unfinished cycle is
  # joined whole.
  defp already_stored(%{state: :done} = cycle, deadline) do
    read = fn -> Ash.load(cycle, :channel_data) end

    with {:ok, %{channel_data: rows}} <-
           Common.retrying(read, deadline, "read the channels of cycle #{cycle.id}"),
         do: {:ok, Map.new(rows, &{&1.role, &1})}
  end

  defp already_stored(_cycle, _deadline), do: {:ok, %{}}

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

  defp store_and_finish(cycle, channels, chunks, already, deadline) do
    acquisition =
      cycle.acquisition || chunks |> Enum.map(& &1.acquisition) |> Enum.min(fn -> nil end)

    by_role =
      chunks |> Enum.filter(&(&1.acquisition == acquisition)) |> Enum.group_by(& &1.role)

    # every channel keeps all of its samples: channels need not have the same
    # number of them (some get a sample only for some records)
    lens =
      for {_role, [first | _] = cs} <- by_role,
          do: Enum.drop(first.len, -1) ++ [Decode.joined_end(cs)]

    # that of the channels a done cycle has, so that their thinned copies match
    stride =
      Enum.find_value(already, fn {_, row} -> row.thin_stride end) || Common.common_stride(lens)

    to_store =
      for channel <- channels,
          cs = by_role[channel.role],
          more?(cs, already[channel.role]),
          do: channel

    stored =
      for channel <- to_store,
          {:ok, row} <- [join_channel(cycle.id, channel, acquisition, stride, deadline)],
          :ok == Common.store_row(row, deadline),
          into: %{},
          do: {channel.role, row}

    # every chunk is kept until all of them are stored
    if map_size(stored) == length(to_store) do
      rows = Map.merge(already, stored)
      {joined, kept} = Enum.split_with(by_role, fn {role, cs} -> joined?(cs, rows[role]) end)
      warn_kept(cycle, Enum.map(kept, &elem(&1, 0)))
      whole? = cycle.complete and not Enum.any?(channels, &List.keymember?(kept, &1.role, 0))
      summary = summary(channels, rows, whole?) |> Map.put(:acquisition, acquisition)

      with :ok <- finish(cycle, summary, stored != %{}, deadline) do
        for {role, _cs} <- joined,
            do: delete_chunks(cycle.id, role, acquisition, rows[role], deadline)

        :ok
      end
    else
      {:retry, :store_failed}
    end
  end

  # Whether joining the chunks gives more samples than `row` has
  defp more?(_chunks, nil), do: true
  defp more?(chunks, row), do: Decode.joined_end(chunks) > List.last(row.len)

  # Whether `row` has all the samples of the chunks
  defp joined?(_chunks, nil), do: false
  defp joined?(chunks, row), do: Decode.covers?(row, chunks)

  defp summary(channels, rows, whole?) do
    Common.summary(channels, for({_, row} <- rows, do: {%{result: row.datainfo}, row}), whole?)
  end

  # only when the cycle ends: every sweep finds such chunks again
  defp warn_kept(%{state: :done}, _roles), do: :ok
  defp warn_kept(_cycle, []), do: :ok

  defp warn_kept(cycle, roles) do
    Logger.warning(
      "Keeping chunks of cycle #{cycle.id} of #{cycle.controller} that can't be joined or whose " <>
        "channel is not described: #{Enum.join(roles, ", ")}"
    )
  end

  defp finish(%{state: :done} = cycle, summary, stored?, deadline) do
    counts = Map.take(summary, [:truncated, :sample_count, :data_bytes])

    if Map.take(cycle, Map.keys(counts)) == counts do
      if stored?, do: Common.broadcast(cycle.sec_node_id, cycle.id)
      :ok
    else
      recount = fn -> SecNodes.recount_acquisition_cycle(cycle, counts) end
      write(recount, cycle, "correct the counts of cycle #{cycle.id}", deadline)
    end
  end

  defp finish(cycle, summary, _stored?, deadline) do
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
    write(done, cycle, "finish cycle #{cycle.id}", deadline)
  end

  defp write(fun, cycle, what, deadline) do
    case Common.retrying(fun, deadline, what) do
      {:ok, _} -> Common.broadcast(cycle.sec_node_id, cycle.id)
      :error -> {:retry, :write_failed}
    end
  end

  # The channel's data row, or `:error`. Chunks that can't be joined give an
  # error too, so they don't keep the other channels from being stored.
  defp join_channel(cycle_id, channel, acquisition, stride, deadline) do
    join = fn ->
      with {:ok, chunks} <-
             SecNodes.acquisition_chunks(cycle_id,
               query: [filter: [role: channel.role, acquisition: acquisition]],
               load: [:data]
             ) do
        case Decode.join(chunks) do
          nil -> {:error, :no_first_sample}
          data -> {:ok, Common.channel_row(cycle_id, channel, data, stride)}
        end
      end
    end

    Common.retrying(join, deadline, "join #{channel.role} of cycle #{cycle_id}")
  end

  # All chunks of a channel or none, so that they can always be joined again. If
  # this fails, the next sweep deletes them.
  defp delete_chunks(cycle_id, role, acquisition, row, deadline) do
    delete = fn ->
      with {:ok, chunks} <-
             SecNodes.acquisition_chunks(cycle_id, query: [filter: [role: role]]),
           {:joined, true} <-
             {:joined,
              joined?(chunks, row) and Enum.all?(chunks, &(&1.acquisition == acquisition))},
           :ok <- SecNodes.delete_acquisition_chunks(cycle_id, role, List.last(row.len)) do
        {:ok, :deleted}
      else
        {:joined, false} -> {:ok, :kept}
        error -> error
      end
    end

    what = "delete the chunks of #{role} of cycle #{cycle_id}"
    Common.retrying(delete, deadline, what)
  end
end
