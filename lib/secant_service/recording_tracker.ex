defmodule SecantService.RecordingTracker do
  @heartbeat_interval 10_000
  # wall clock ahead of the monotonic clock by more than this: a suspend
  @suspend_threshold 30_000
  # a value this recent counts as the start of recording
  @lookback 2_000
  @stop_budget 5_000

  @moduledoc """
  Records when a session was being recorded, as `SecantService.SecNodes.RecordingSpan`s.
  Between them the plots have gaps, and the live plots are told of each start and end.

  Recording is possible while the node is `:initialized`, `active`, and reported under this
  session's uuid. When that becomes true the tracker is *armed*, and the next value opens a
  span: the client keeps `active` across a disconnect, so only a value shows that they flow
  again. Only at the start of the tracker a span opens at once.

  ## The end of a span

    * `:disconnected`: the node left `:initialized`, or its state machine died
    * `:deactivated`: `active` turned false
    * `:stopped`: the node has another uuid, or the services were stopped
    * `:interrupted`: the host was suspended, or the span was found left open. It
      ends at its last heartbeat (one every #{div(@heartbeat_interval, 1000)} s)

  A crash of the tracker leaves its span open. The next tracker carries it on if it was
  opened in this recording period (`new_period/0`), is still alive
  (`RecordingSpan.alive?/2`) and recording is possible. After a restart of the service,
  however short, it is never carried on: the values in between were not stored.

  ## Writing

  Rows are written again with the next heartbeat when the database can't be reached. On stop
  there are #{div(@stop_budget, 1000)} s for what is left. If another copy of the service
  records the session, its span is left alone.
  """
  use GenServer
  require Logger

  alias SecantService.ClientEvents
  alias SecantService.ClientNode
  alias SecantService.PlotCache
  alias SecantService.RowQueue
  alias SecantService.SecNodes
  alias SecantService.SecNodes.RecordingSpan
  alias SecantService.Topics

  # the ids of the spans opened in the current recording period
  @period_table :secant_service_recording_period

  @doc """
  Starts a recording period: a time in which the services record without a
  pause. Only spans of the current period are carried on.

  The first caller owns the table of their ids. It has to outlive every tracker.
  """
  def new_period do
    case :ets.whereis(@period_table) do
      :undefined -> :ets.new(@period_table, [:named_table, :public, :set])
      _table -> :ets.delete_all_objects(@period_table)
    end

    :ok
  end

  @doc """
  Whether a session was recorded before: in an earlier recording period, or in
  this one with an interruption since.
  """
  def recorded_before?(uuid) do
    # in this order: the tracker may be closing the open span meanwhile
    with {:ok, span} <- SecNodes.open_span(uuid) do
      if span != nil and not this_period?(span.id),
        do: {:ok, true},
        else: SecNodes.closed_span?(uuid)
    end
  end

  def start_link(node_db), do: GenServer.start_link(__MODULE__, node_db)

  def child_spec(node_db) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [node_db]},
      shutdown: @stop_budget + 3_000
    }
  end

  @impl true
  def init(node_db) do
    Process.flag(:trap_exit, true)

    state = %{
      node_id: node_db.node_id,
      uuid: node_db.uuid,
      address: Topics.node_address(node_db.node_id),
      # state, active and uuid as last reported, nil until the snapshot
      node: nil,
      monitor: nil,
      # :starting until a span left open is settled, then :idle, :armed or :recording
      status: :starting,
      span: nil,
      # the last value since the last :initialized report and the last close
      last_update_at: nil,
      clock: clock(),
      queue: %RowQueue{}
    }

    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state) do
    ClientEvents.subscribe([:state_change, :conn_state, {:value_update, state.node_id}])
    schedule_beat()

    {:noreply, state |> snapshot() |> settle_left_open() |> flush()}
  end

  @impl true
  def handle_info(:beat, state) do
    schedule_beat()

    state =
      state
      |> check_clock()
      |> snapshot()
      |> settle_left_open()
      |> heartbeat()
      |> resume()
      |> flush()

    {:noreply, state}
  end

  def handle_info({:state_change, address, node_state}, %{address: address} = state) do
    state = check_clock(state)
    node = ClientNode.from_state(node_state)

    state =
      if node.state == :initialized,
        do: %{state | last_update_at: nil},
        else: state

    # This is the first report if the snapshot got no answer. `active` can be stale
    # then, so only a value opens a span.
    state = settle_left_open(%{state | node: node}, fn state, _now -> state end)
    {:noreply, state |> monitor() |> evaluate() |> flush()}
  end

  def handle_info({:state_change, _other, _}, state), do: {:noreply, state}

  def handle_info({:conn_state, address, active}, %{address: address, node: %{} = node} = state) do
    state = check_clock(state)
    {:noreply, %{state | node: %{node | active: active}} |> evaluate() |> flush()}
  end

  def handle_info({:conn_state, _address, _active}, state), do: {:noreply, state}

  def handle_info({:value_update, _module, _param, _report}, state) do
    state = check_clock(state)
    now = now_ms(state)
    state = %{state | last_update_at: now}

    state =
      case state.status do
        :armed -> open(state, now)
        _ -> state
      end

    {:noreply, flush(state)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{monitor: ref} = state) do
    state = check_clock(state)
    node = state.node && %{state.node | state: :disconnected}
    {:noreply, %{state | monitor: nil, node: node} |> evaluate() |> flush()}
  end

  # from the write tasks, which are linked
  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  def handle_info(message, state), do: {:noreply, written(state, message)}

  @impl true
  def terminate(reason, state) do
    state = check_clock(state)

    if clean?(reason) and state.status == :recording do
      now = now_ms(state)
      PlotCache.recording({state.node_id, state.uuid}, :stopped, now, :stopped)
      state |> close(now, :stopped, notify?: false) |> drain()
    else
      drain(state)
    end

    :ok
  end

  defp clean?(reason), do: reason in [:normal, :shutdown] or match?({:shutdown, _}, reason)

  defp snapshot(%{node: nil} = state) do
    case ClientNode.snapshot(state.node_id) do
      {:ok, pid, node} -> %{state | node: node, monitor: Process.monitor(pid)}
      :error -> state
    end
  end

  defp snapshot(state), do: state

  # monitors the state machine again after it restarted
  defp monitor(%{monitor: nil} = state) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, state.node_id) do
      [{pid, _}] -> %{state | monitor: Process.monitor(pid)}
      [] -> state
    end
  end

  defp monitor(state), do: state

  defp possible?(%{node: %{state: :initialized, active: true, uuid: uuid}, uuid: uuid}),
    do: true

  defp possible?(_state), do: false

  # `start` is called once the span that an earlier tracker of this session left open,
  # if any, is carried on or closed.
  defp settle_left_open(state, start \\ &start/2)

  defp settle_left_open(%{status: :starting, node: %{}} = state, start) do
    case read_open_span(state.uuid) do
      {:ok, left_open} ->
        state = %{state | status: :idle}
        now = now_ms(state)

        case left_open do
          nil ->
            start.(state, now)

          span ->
            alive = DateTime.to_unix(span.alive_until, :millisecond)

            if possible?(state) and this_period?(span.id) and RecordingSpan.alive?(alive, now) do
              Logger.info("Carrying on the recording span of #{state.uuid}")
              %{state | status: :recording, span: from_record(span)} |> beat_row()
            else
              state
              |> enqueue(close_row(from_record(span), alive, :interrupted, state.uuid))
              |> start.(now)
            end
        end

      {:error, error} ->
        Logger.warning("Could not read the open recording span: #{inspect(error, limit: 5)}")
        state
    end
  end

  defp settle_left_open(state, _start), do: state

  # the values of an active node were flowing before the tracker started
  defp start(state, now) do
    if possible?(state), do: open(state, now), else: state
  end

  defp evaluate(%{status: :starting} = state), do: state

  defp evaluate(state) do
    now = now_ms(state)

    case {possible?(state), state.status} do
      {true, :idle} -> arm(state, now)
      {false, :armed} -> %{state | status: :idle}
      {false, :recording} -> close(state, now, close_reason(state))
      _ -> state
    end
  end

  # The client can broadcast the first values before it reports the node active.
  # Arrival decides, not the time: a fast node's values can come in the same ms.
  defp arm(state, now) do
    case state.last_update_at do
      at when is_integer(at) and now - at < @lookback -> open(state, at)
      _ -> %{state | status: :armed}
    end
  end

  defp close_reason(%{node: %{uuid: uuid}, uuid: mine}) when uuid != mine, do: :stopped
  defp close_reason(%{node: %{state: :initialized}}), do: :deactivated
  defp close_reason(_state), do: :disconnected

  defp open(state, at) do
    span = %{id: Ecto.UUID.generate(), started_at: at, alive_until: max(at, now_ms(state))}
    remember(span.id)
    PlotCache.recording({state.node_id, state.uuid}, :resumed, at)

    %{state | status: :recording, span: span}
    |> enqueue(row(state, span))
  end

  defp close(state, at, reason, opts \\ []) do
    if Keyword.get(opts, :notify?, true),
      do: PlotCache.recording({state.node_id, state.uuid}, :stopped, at, reason)

    %{state | status: :idle, span: nil, last_update_at: nil}
    |> enqueue(close_row(state.span, at, reason, state.uuid))
  end

  defp heartbeat(%{status: :recording, span: span} = state) do
    %{state | span: %{span | alive_until: max(span.alive_until, now_ms(state))}}
    |> beat_row()
  end

  defp heartbeat(state), do: state

  defp beat_row(state), do: enqueue(state, row(state, state.span))

  defp row(state, span) do
    %{
      id: span.id,
      sec_node_id: state.uuid,
      started_at: ms_to_datetime(span.started_at),
      alive_until: ms_to_datetime(span.alive_until),
      ended_at: nil,
      end_reason: nil
    }
  end

  defp close_row(span, at, reason, sec_node_id) do
    %{
      id: span.id,
      sec_node_id: sec_node_id,
      started_at: ms_to_datetime(span.started_at),
      alive_until: ms_to_datetime(at),
      ended_at: ms_to_datetime(at),
      end_reason: reason
    }
  end

  defp from_record(record) do
    %{
      id: record.id,
      started_at: DateTime.to_unix(record.started_at, :millisecond),
      alive_until: DateTime.to_unix(record.alive_until, :millisecond)
    }
  end

  # Without the table (its owner is restarting, and stops us too) no span is of this period.
  defp this_period?(id), do: in_period_table(&:ets.member(&1, id))
  defp remember(id), do: in_period_table(&:ets.insert(&1, {id}))
  defp forget(id), do: in_period_table(&:ets.delete(&1, id))

  defp in_period_table(fun) do
    fun.(@period_table)
  rescue
    ArgumentError -> false
  end

  # The monotonic clock stands still while the host is suspended (Linux), the wall
  # clock does not. A busy BEAM advances both alike.
  defp check_clock(state) do
    {os, mono} = now = clock()
    {prev_os, prev_mono} = state.clock
    state = %{state | clock: now}

    if os - prev_os - (mono - prev_mono) > @suspend_threshold and state.status == :recording do
      Logger.warning("Host was suspended, recording of #{state.uuid} interrupted")
      state = close(state, state.span.alive_until, :interrupted)
      if possible?(state), do: %{state | status: :armed}, else: state
    else
      state
    end
  end

  defp clock do
    case Application.get_env(:secant_service, :recording_tracker_clock) do
      nil -> {System.os_time(:millisecond), System.monotonic_time(:millisecond)}
      fun -> fun.()
    end
  end

  defp now_ms(%{clock: {os, _mono}}), do: os

  defp stop_budget,
    do: Application.get_env(:secant_service, :recording_tracker_stop_budget, @stop_budget)

  defp ms_to_datetime(ms), do: DateTime.from_unix!(ms * 1000, :microsecond)

  defp schedule_beat do
    interval =
      Application.get_env(:secant_service, :recording_tracker_interval, @heartbeat_interval)

    Process.send_after(self(), :beat, interval)
  end

  defp writer, do: Application.get_env(:secant_service, :record_span, &SecNodes.record_span/1)

  defp enqueue(state, row), do: %{state | queue: RowQueue.put(state.queue, row)}
  defp flush(state), do: %{state | queue: RowQueue.flush(state.queue, writer())}
  defp resume(state), do: %{state | queue: RowQueue.resume(state.queue)}
  defp pause(state), do: %{state | queue: RowQueue.pause(state.queue)}

  defp written(state, message) do
    case RowQueue.result(state.queue, message) do
      :ignore ->
        state

      {:written, row, queue} ->
        if row.ended_at, do: forget(row.id)
        flush(%{state | queue: queue})

      {:retry, _error, queue} ->
        %{state | queue: queue}

      {:refused, row, error, queue} ->
        %{state | queue: queue} |> refused(row, error) |> flush()
    end
  end

  defp refused(state, row, error) do
    if open_conflict?(row, error) do
      resolve_conflict(state, row)
    else
      log_dropped(row, error)
      %{state | queue: RowQueue.drop(state.queue, row)}
    end
  end

  defp open_conflict?(%{ended_at: nil}, error),
    do: inspect(error, limit: :infinity) =~ "recording_spans_one_open_per_session_index"

  defp open_conflict?(_row, _error), do: false

  # Another span of this session is open. `row`, or a newer one of its span, is still
  # waiting.
  defp resolve_conflict(state, row) do
    case read_open_span(state.uuid) do
      {:ok, %{} = other} ->
        alive = DateTime.to_unix(other.alive_until, :millisecond)
        alive? = RecordingSpan.alive?(alive, now_ms(state))
        current? = state.span != nil and state.span.id == row.id

        case {alive?, this_period?(other.id)} do
          {true, true} when current? -> carry_on(state, row, other)
          {true, false} -> pause(state)
          _ -> close_first(state, other, alive)
        end

      _ ->
        # unreadable, or closed meanwhile
        pause(state)
    end
  end

  # our span continues under the id of `other`
  defp carry_on(state, row, other) do
    span = %{state.span | id: other.id, started_at: from_record(other).started_at}

    queue =
      state.queue
      |> RowQueue.drop(row)
      |> RowQueue.update(fn rows ->
        Enum.map(rows, &if(&1.id == row.id, do: %{&1 | id: other.id}, else: &1))
      end)

    beat_row(%{state | span: span, queue: queue})
  end

  defp close_first(state, other, alive) do
    close_row = close_row(from_record(other), alive, :interrupted, state.uuid)
    %{state | queue: RowQueue.update(state.queue, &[close_row | &1])}
  end

  # an unreachable database can also show as an exit
  defp read_open_span(uuid) do
    SecNodes.open_span(uuid)
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, reason}
  end

  defp drain(state) do
    deadline = System.monotonic_time(:millisecond) + stop_budget()
    {done, queue} = RowQueue.drain(state.queue, writer(), deadline)
    for {row, error} <- done.refused, do: log_dropped(row, error)

    with [_ | _] = lost <- RowQueue.rows(queue) do
      Logger.warning(
        "Could not write #{length(lost)} recording span changes of #{state.uuid} on stop: " <>
          describe(done.error)
      )
    end
  end

  defp log_dropped(row, error),
    do: Logger.error("Dropped a recording span change of #{row.sec_node_id}: #{describe(error)}")

  # an Ash error nests the cause deeper than a limited `inspect/2` shows
  defp describe(error) when is_exception(error),
    do: error |> Exception.message() |> String.slice(0, 500)

  defp describe(reason), do: inspect(reason, limit: 5)
end
