defmodule SecantService.NodeDBWriter do
  @batch_interval 10_000
  @max_batch_size 1000
  # A reading costs @row_weight plus one per number (or 8 bytes of text) in
  # its value and qualifiers, so the buffer is bounded by memory, not count:
  # about 50k scalar readings or 1k spectra of 1000 points.
  @row_weight 20
  @max_buffered_weight 1_000_000
  @max_retry_delay 30_000
  # what terminate/2 may take; the child's shutdown is a little longer
  @stop_budget 25_000
  # after the client did not say which session a node is in
  @ask_client_again 1_000

  @moduledoc """
  Records what a node sends: every value update becomes a `Reading`, written
  in batches (every #{div(@batch_interval, 1000)} s, or sooner at #{@max_batch_size} readings).

  The record is faithful: a value is stored every time it arrives with a new
  timestamp, even if it did not change, and two different values with the
  same timestamp are both stored. Only an exact repeat of the last reading of
  a parameter (same timestamp, value and qualifiers) is skipped. Nodes resend their
  current values with the original timestamps when they are activated again,
  e.g. after a reconnect; those are repeats. The last stored reading of each
  parameter is loaded at start, so that also holds across restarts of the
  node services.

  Values already known when the writer starts (`NodeValues`) are written as
  well, unless they are not newer than what is stored: `NodeValues` keeps the
  timestamp of the last *change*, so after a restart of the writer alone it
  can hold an older reading of a value that has been stored since.

  Values that come once the client reports the node under another uuid belong to
  the session of its new description, and are ignored (`SecantService.ClientNode`).

  ## Writing

  One write is in flight at a time, in a task, so a slow database neither
  blocks this process nor piles up connections. Readings arriving meanwhile
  are buffered and go out with the next write, oldest first, at most
  #{@max_batch_size} per statement. Each statement is a transaction: all of
  it is stored or none.

    * When a write fails because the database can't be reached (or for a
      reason that may pass), the readings go back to the front of the buffer
      and are retried, backing off up to #{div(@max_retry_delay, 1000)} s.
    * When a write fails for any other reason, the batch is split until the
      failing readings are found. A single reading is dropped, and logged,
      only if the database answers otherwise: a reading of a parameter that
      was deleted, say, or one the code can't write. A deleted parameter is
      no longer recorded: its buffered readings are dropped and later ones
      ignored.
    * The buffer is bounded by size (about 50k scalar readings, fewer for
      arrays). A full buffer is written at once. If it can't be, because a
      write is in flight or failing, the oldest readings are dropped, and
      logged.
    * On stop (e.g. a description change) the buffer is written before the
      writer exits, within #{div(@stop_budget, 1000)} s.

  Delivery is at least once: a write cut off while committing may be sent
  again, so in rare cases a reading is stored twice. A write that crashes
  while splitting a batch sends again only the readings it had not stored.

  Telemetry:

    * `[:secant_service, :node_db_writer, :write]`: `duration`, `stored`
      readings; metadata `equipment_id`, `result` (`:ok` or `:retry`).
    * `[:secant_service, :node_db_writer, :dropped]`: `count`; metadata
      `equipment_id`, `reason` (`:rejected`, `:overflow` or `:stop`).
  """
  use GenServer
  require Logger

  alias SecantService.ClientNode
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading
  alias SecantService.SecNodes.Reading.Storage
  alias SecantService.Topics

  @pubsub_name :secant_client_pubsub

  def start_link(node_db) do
    GenServer.start_link(__MODULE__, node_db,
      name: {:via, Registry, {Registry.NodeDBWriter, node_db.uuid}}
    )
  end

  @doc """
  The readings of `parameter_ids` received but not yet stored (buffered or
  being written), oldest first, as rows (`Reading.Storage.to_row/4`). A
  plot that loads from the database adds them, so it does not miss the
  last seconds before the next write. Empty when the node has no writer.
  """
  def pending(uuid, parameter_ids) do
    GenServer.call({:via, Registry, {Registry.NodeDBWriter, uuid}}, {:pending, parameter_ids})
  catch
    :exit, _ -> []
  end

  def child_spec(node_db) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [node_db]},
      shutdown: @stop_budget + 5_000
    }
  end

  @impl true
  def init(node_db) do
    # Trap exits so terminate/2 runs (and stores the buffer) when the node
    # services are shut down, e.g. on a description change.
    Process.flag(:trap_exit, true)
    Phoenix.PubSub.subscribe(@pubsub_name, Topics.value_update(node_db.node_id))
    Phoenix.PubSub.subscribe(@pubsub_name, "state_change")
    Phoenix.PubSub.subscribe(@pubsub_name, "descriptive_data_change")

    parameters = build_parameter_cache(node_db.uuid)

    Logger.debug(
      "Started DB writer for #{node_db.equipment_id} (#{node_db.uuid}), #{map_size(parameters)} parameters"
    )

    schedule_batch_flush()
    send(self(), :write_initial_values)

    {:ok,
     %{
       equipment_id: node_db.equipment_id,
       node_id: node_db.node_id,
       uuid: node_db.uuid,
       address: Topics.node_address(node_db.node_id),
       # the client reports the node under another uuid
       other_session?: false,
       parameters: parameters,
       last: load_last_readings(parameters),
       # ids of parameters deleted while recording
       deleted: MapSet.new(),
       # oldest first
       queue: :queue.new(),
       queued: 0,
       weight: 0,
       max_weight: config(:writer_max_buffered_weight, @max_buffered_weight),
       # %{task: Task.t(), rows: rows, settled: n, rejected: list} of the
       # write in flight; its first `settled` rows are stored or dropped
       # (`rejected`, see insert/2)
       in_flight: nil,
       # delay of the last retry while writes fail, nil once one succeeds
       retry_delay: nil,
       retry_pending?: false
     }, {:continue, :check_session}}
  end

  # The description may have changed before the subscription: known before any
  # value is handled
  @impl true
  def handle_continue(:check_session, state) do
    case ClientNode.snapshot(state.node_id) do
      {:ok, _pid, node} -> {:noreply, check_session(state, node)}
      :error -> {:noreply, state}
    end
  end

  @impl true
  def handle_call({:pending, ids}, _from, state) do
    ids = MapSet.new(ids)
    in_flight = if state.in_flight, do: state.in_flight.rows, else: []
    queued_rows = state.queue |> :queue.to_list() |> Enum.map(&elem(&1, 0))

    rows = Enum.filter(in_flight ++ queued_rows, &MapSet.member?(ids, &1.parameter_id))

    {:reply, rows, state}
  end

  @impl true
  def handle_info({:value_update, _, _, _}, %{other_session?: true} = state),
    do: {:noreply, state}

  def handle_info({:value_update, module, parameter, [value, qualifiers]}, state) do
    {:noreply, state |> add(module, parameter, value, qualifiers, :live) |> maybe_flush()}
  end

  def handle_info({report, address, node}, %{address: address} = state)
      when report in [:state_change, :description_change],
      do: {:noreply, check_session(state, node)}

  def handle_info({report, _other, _node}, state)
      when report in [:state_change, :description_change],
      do: {:noreply, state}

  def handle_info(:flush_parameter_batch, state) do
    schedule_batch_flush()
    {:noreply, flush(state)}
  end

  def handle_info(:retry_write, state) do
    {:noreply, flush(%{state | retry_pending?: false})}
  end

  # The write in flight is done with its first rows (see insert/2)
  def handle_info({:settled, pid, count, rejected}, %{in_flight: %{task: %{pid: pid}}} = state) do
    {:noreply, %{state | in_flight: settle(state.in_flight, count, rejected)}}
  end

  # The write in flight is done
  def handle_info({ref, result}, %{in_flight: %{task: %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, written(state, result)}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, reason},
        %{in_flight: %{task: %{ref: ref}}} = state
      ) do
    Logger.error("Writing readings of #{state.equipment_id} crashed: #{inspect(reason)}")
    # what it stored or dropped before (its messages come before the :DOWN)
    %{rows: rows, settled: settled, rejected: rejected} = state.in_flight

    result =
      case Enum.drop(rows, settled) do
        [] -> {:ok, rejected}
        unsent -> {:retry, unsent, rejected}
      end

    {:noreply, written(state, result)}
  end

  # The node services start after the node was described; whatever the node
  # reported before that is in NodeValues. Buffered first, so it is written
  # before anything that arrives later.
  def handle_info(:write_initial_values, %{other_session?: true} = state), do: {:noreply, state}

  def handle_info(:write_initial_values, state) do
    with {:ok, values} <- SecantService.NodeValues.get_values(state.node_id),
         [_ | _] = reports <- reports(values, state.parameters),
         # asked after they were read: they can be those of a new description
         {:ok, _pid, node} <- ClientNode.snapshot(state.node_id) do
      state = check_session(state, node)
      reports = if state.other_session?, do: [], else: reports

      state =
        Enum.reduce(reports, state, fn {module, param, [value, qualifiers]}, state ->
          add(state, module, param, value, qualifiers, :initial)
        end)

      Logger.debug("Writing the initial values for #{state.equipment_id}")
      {:noreply, flush(state)}
    else
      [] ->
        {:noreply, state}

      # the node is in a handshake: whose values they are is not known yet
      :error ->
        Process.send_after(self(), :write_initial_values, @ask_client_again)
        {:noreply, state}

      {:error, reason} ->
        Logger.warning(
          "Could not get initial values for #{state.equipment_id}: #{inspect(reason)}"
        )

        {:noreply, state}
    end
  end

  def handle_info(msg, state) do
    Logger.debug("NodeDBWriter received unhandled message: #{inspect(msg)}")
    {:noreply, state}
  end

  @impl true
  def terminate(reason, state) do
    # Before the services are gone (e.g. on a description change): the write
    # in flight finishes, then the buffer is written, all within the budget.
    deadline = System.monotonic_time(:millisecond) + @stop_budget

    unsent =
      case state.in_flight do
        nil ->
          []

        %{task: task, rows: rows} = in_flight ->
          unsent(state, task, rows, in_flight, deadline)
      end

    queued_rows = state.queue |> :queue.to_list() |> Enum.map(&elem(&1, 0))

    case write_by(unsent ++ queued_rows, deadline, state) do
      0 ->
        :ok

      lost ->
        Logger.error(
          "Lost #{lost} readings of #{state.equipment_id}: could not write them on stop"
        )

        dropped(state, :stop, lost)
    end

    Logger.debug("Stopping NodeDBWriter for #{state.equipment_id} (#{inspect(reason)})")
    :ok
  end

  # Writes the rows in statements of @max_batch_size until the deadline;
  # returns how many could not be written.
  defp write_by(rows, deadline, state) do
    rows
    |> Enum.chunk_every(@max_batch_size)
    |> Enum.reduce(0, fn
      chunk, 0 ->
        parent = self()

        task =
          Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
            insert(chunk, &send(parent, {:settled, self(), &1, &2}))
          end)

        state |> unsent(task, chunk, %{settled: 0, rejected: []}, deadline) |> length()

      chunk, lost ->
        lost + length(chunk)
    end)
  end

  # The rows of a write that are not stored once it is done or the deadline
  # passed. A statement cut off is rolled back, so the rows after those the
  # write had settled are unsent.
  defp unsent(state, task, rows, progress, deadline) do
    case Task.yield(task, remaining(deadline)) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, rejected}} ->
        report_rejected(state, rejected)
        []

      {:ok, {:retry, left, rejected}} ->
        report_rejected(state, rejected)
        left

      _ ->
        %{settled: settled, rejected: rejected} = receive_settled(task.pid, progress)
        report_rejected(state, rejected)
        Enum.drop(rows, settled)
    end
  end

  defp receive_settled(pid, progress) do
    receive do
      {:settled, ^pid, count, rejected} ->
        receive_settled(pid, settle(progress, count, rejected))
    after
      0 -> progress
    end
  end

  defp settle(progress, count, rejected),
    do: %{progress | settled: progress.settled + count, rejected: progress.rejected ++ rejected}

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  defp reports(values, parameters) do
    for {{module, param}, _} <- parameters,
        %{data_report: [_value, _qualifiers] = report} <- [get_in(values, [module, param])],
        do: {module, param, report}
  end

  defp check_session(state, node),
    do: %{state | other_session?: ClientNode.other_session?(node, state.uuid)}

  # -- batching ----------------------------------------------------------------

  defp add(state, module, param, value, qualifiers, source) do
    qualifiers = qualifiers || %{}

    with %{} = parameter <- param_or_warn(state, module, param),
         %{} = row <- Storage.to_row(value, parameter, timestamp(qualifiers), qualifiers),
         fingerprint = Storage.fingerprint(row),
         last = Map.get(state.last, parameter.id),
         true <- keep?(source, fingerprint, last) do
      # `last` is the newest reading received and not dropped: a buffered
      # reading is retried until it is stored, so a repeat of it is a repeat.
      w = weight(row)

      %{
        state
        | queue: :queue.in({row, w}, state.queue),
          queued: state.queued + 1,
          weight: state.weight + w,
          last: Map.put(state.last, parameter.id, fingerprint)
      }
      |> limit_buffer()
    else
      _ -> state
    end
  end

  # anything the node sends is kept, except an exact repeat of the last reading
  defp keep?(_source, _fingerprint, nil), do: true
  defp keep?(:live, fingerprint, last), do: not Storage.same?(fingerprint, last)

  # a value known from before the writer started is only new if it is newer
  defp keep?(:initial, fingerprint, last),
    do: DateTime.compare(elem(fingerprint, 0), elem(last, 0)) == :gt

  # How much a buffered reading costs, roughly in machine words
  defp weight(row) do
    value = Enum.find_value(Reading.value_columns(), &Map.get(row, &1))
    @row_weight + elements(value) + if(row.qualifiers, do: elements(row.qualifiers), else: 0)
  end

  defp elements(list) when is_list(list), do: 1 + Enum.sum_by(list, &elements/1)

  # a list, because the node's names may include `__struct__`
  defp elements(map) when is_map(map),
    do:
      1 +
        (map
         |> Map.to_list()
         |> Enum.sum_by(fn {name, value} -> elements(name) + elements(value) end))

  defp elements(text) when is_binary(text), do: 1 + div(byte_size(text), 8)
  defp elements(_other), do: 1

  # Over the limit, writes what is buffered. If that is not possible now, drops
  # the oldest readings down to 90% of the limit, so a full buffer trims (and
  # logs) once per many readings, not on every one.
  defp limit_buffer(%{weight: weight, max_weight: max} = state) when weight > max do
    state = flush(state)

    case if(state.weight > max, do: drop_oldest(state, div(max * 9, 10), 0), else: {state, 0}) do
      {state, 0} ->
        state

      {state, count} ->
        Logger.error(
          "Readings of #{state.equipment_id} can't be written, dropped the oldest #{count}"
        )

        dropped(state, :overflow, count)
        state
    end
  end

  defp limit_buffer(state), do: state

  defp drop_oldest(%{weight: weight} = state, target, count) when weight <= target,
    do: {state, count}

  # the newest is kept, even if it is over the limit on its own
  defp drop_oldest(%{queued: 1} = state, _target, count), do: {state, count}

  defp drop_oldest(state, target, count) do
    {{:value, {row, w}}, queue} = :queue.out(state.queue)

    # never stored: a resend of it must not count as a repeat
    last =
      if Map.get(state.last, row.parameter_id) == Storage.fingerprint(row),
        do: Map.delete(state.last, row.parameter_id),
        else: state.last

    state = %{
      state
      | queue: queue,
        queued: state.queued - 1,
        weight: state.weight - w,
        last: last
    }

    drop_oldest(state, target, count + 1)
  end

  defp param_or_warn(state, module, param) do
    case Map.get(state.parameters, {module, param}) do
      nil ->
        Logger.warning("Parameter not in cache (skipping): #{module}:#{param}")
        nil

      parameter ->
        # deleted while recording, see forget_deleted/2
        if parameter.id in state.deleted, do: nil, else: parameter
    end
  end

  defp timestamp(%{t: t}), do: t
  defp timestamp(%{"t" => t}), do: t
  defp timestamp(_qualifiers), do: DateTime.utc_now()

  defp maybe_flush(%{queued: queued} = state) when queued >= @max_batch_size, do: flush(state)
  defp maybe_flush(state), do: state

  defp schedule_batch_flush do
    Process.send_after(self(), :flush_parameter_batch, @batch_interval)
  end

  # -- writing -----------------------------------------------------------------

  # Starts a write of the oldest buffered readings, unless one is in flight
  # or a retry is pending (then that comes first).
  defp flush(%{queued: 0} = state), do: state
  defp flush(%{in_flight: %{}} = state), do: state
  defp flush(%{retry_pending?: true} = state), do: state

  defp flush(state) do
    count = min(state.queued, @max_batch_size)
    {taken, rest} = :queue.split(count, state.queue)
    entries = :queue.to_list(taken)
    {rows, weights} = Enum.unzip(entries)
    equipment_id = state.equipment_id
    parent = self()

    task =
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
        timed_insert(rows, equipment_id, &send(parent, {:settled, self(), &1, &2}))
      end)

    %{
      state
      | queue: rest,
        queued: state.queued - count,
        weight: state.weight - Enum.sum(weights),
        in_flight: %{task: task, rows: rows, settled: 0, rejected: []}
    }
  end

  defp written(state, {:ok, rejected}) do
    report_rejected(state, rejected)
    state = %{state | in_flight: nil, retry_delay: nil} |> forget_deleted(rejected)
    # more than a batch was buffered (e.g. after an outage), or a reading that
    # is over the limit alone: keep going
    if state.queued >= @max_batch_size or state.weight > state.max_weight,
      do: flush(state),
      else: state
  end

  defp written(state, {:retry, rows, rejected}) do
    state = forget_deleted(state, rejected)

    case without_deleted(state, rows) do
      # all of a parameter just found deleted: nothing to retry
      [] ->
        written(state, {:ok, rejected})

      rows ->
        report_rejected(state, rejected)
        retry_later(state, rows)
    end
  end

  defp retry_later(state, rows) do
    delay =
      if state.retry_delay,
        do: min(state.retry_delay * 2, @max_retry_delay),
        else: config(:writer_retry_delay, 1_000)

    Logger.warning(
      "Could not write #{length(rows)} readings of #{state.equipment_id}, retrying in #{delay} ms"
    )

    Process.send_after(self(), :retry_write, delay)

    entries = Enum.map(rows, &{&1, weight(&1)})

    %{
      state
      | in_flight: nil,
        retry_delay: delay,
        retry_pending?: true,
        # back in front of the buffer: they are older than anything in it
        queue: :queue.join(:queue.from_list(entries), state.queue),
        queued: state.queued + length(entries),
        weight: state.weight + Enum.sum_by(entries, &elem(&1, 1))
    }
    |> limit_buffer()
  end

  defp report_rejected(_state, []), do: :ok

  defp report_rejected(state, [%{reason: reason} | _] = rejected) do
    Logger.error(
      "Dropped #{length(rejected)} readings of #{state.equipment_id} that can't be stored, e.g. " <>
        reason
    )

    dropped(state, :rejected, length(rejected))
  end

  # A parameter the database no longer has (deleted while recording) is not
  # recorded any more: each of its readings would only fail a statement and
  # be dropped after splitting the batch.
  defp forget_deleted(state, rejected) do
    case for(%{deleted: id} <- rejected, id not in state.deleted, uniq: true, do: id) do
      [] ->
        state

      ids ->
        names =
          for {{module, param}, %{id: id}} <- state.parameters,
              id in ids,
              do: "#{module}:#{param}"

        Logger.warning(
          "Parameters of #{state.equipment_id} were deleted, no longer recording them: " <>
            Enum.join(names, ", ")
        )

        state = %{
          state
          | deleted: MapSet.union(state.deleted, MapSet.new(ids)),
            last: Map.drop(state.last, ids)
        }

        buffered = without_deleted(state, :queue.to_list(state.queue))

        %{
          state
          | queue: :queue.from_list(buffered),
            queued: length(buffered),
            weight: Enum.sum_by(buffered, &elem(&1, 1))
        }
    end
  end

  # The rows (or `{row, weight}` entries) that are not of a deleted parameter;
  # the others are dropped
  defp without_deleted(%{deleted: deleted} = state, entries) do
    if MapSet.size(deleted) == 0 do
      entries
    else
      {gone, kept} = Enum.split_with(entries, &(entry_parameter_id(&1) in deleted))

      if gone != [] do
        Logger.warning(
          "Dropped #{length(gone)} buffered readings of deleted parameters of #{state.equipment_id}"
        )

        dropped(state, :rejected, length(gone))
      end

      kept
    end
  end

  defp entry_parameter_id({row, _weight}), do: row.parameter_id
  defp entry_parameter_id(row), do: row.parameter_id

  defp dropped(state, reason, count) do
    :telemetry.execute([:secant_service, :node_db_writer, :dropped], %{count: count}, %{
      equipment_id: state.equipment_id,
      reason: reason
    })
  end

  defp timed_insert(rows, equipment_id, on_settled) do
    start = System.monotonic_time()
    result = insert(rows, on_settled)

    {stored, outcome} =
      case result do
        {:ok, rejected} -> {length(rows) - length(rejected), :ok}
        {:retry, left, rejected} -> {length(rows) - length(left) - length(rejected), :retry}
      end

    :telemetry.execute(
      [:secant_service, :node_db_writer, :write],
      %{duration: System.monotonic_time() - start, stored: stored},
      %{equipment_id: equipment_id, result: outcome}
    )

    result
  end

  @doc false
  # Inserts the rows: `{:ok, rejected}`, or `{:retry, unsent_rows, rejected}`
  # when the database could not be reached. `rejected` lists the rows dropped
  # because they can't be stored, as `%{reason: text}`, with `deleted:
  # parameter_id` when the parameter is gone; they are found by splitting the
  # batch. The rows are settled (stored or dropped) in order, and
  # `on_settled` is called with the count and the rejected ones each time
  # some are.
  def insert(rows, on_settled \\ fn _count, _rejected -> :ok end)

  def insert([], _on_settled), do: {:ok, []}

  def insert(rows, on_settled) do
    case attempt(rows) do
      :ok ->
        settled({:ok, []}, rows, on_settled)

      {:partial, rejected} ->
        settled({:ok, rejected}, rows, on_settled)

      :unreachable ->
        {:retry, rows, []}

      {:deleted, reason} when length(rows) == 1 ->
        [row] = rows

        settled(
          {:ok, [%{reason: describe_row(row, reason), deleted: row.parameter_id}]},
          rows,
          on_settled
        )

      {:failed, reason} when length(rows) == 1 ->
        # A failure we can't tell from an outage: drop the row only if the
        # database answers otherwise
        if db_reachable?(),
          do: settled({:ok, [%{reason: describe_row(hd(rows), reason)}]}, rows, on_settled),
          else: {:retry, rows, []}

      {_failed, _reason} ->
        {first, second} = Enum.split(rows, div(length(rows), 2))

        case insert(first, on_settled) do
          {:ok, rejected} ->
            case insert(second, on_settled) do
              {:ok, more} -> {:ok, rejected ++ more}
              {:retry, left, more} -> {:retry, left, rejected ++ more}
            end

          {:retry, left, rejected} ->
            {:retry, left ++ second, rejected}
        end
    end
  end

  defp settled({:ok, rejected} = result, rows, on_settled) do
    on_settled.(length(rows), rejected)
    result
  end

  defp describe_row(row, reason), do: "#{inspect(row)}: #{reason}"

  defp attempt(rows) do
    case inserter().(rows) do
      %Ash.BulkResult{status: :success} ->
        :ok

      # rows Ash itself refused (e.g. a value it can't cast); the others are stored
      %Ash.BulkResult{status: :partial_success, errors: errors} ->
        {:partial, Enum.map(errors, &%{reason: describe(&1)})}

      %Ash.BulkResult{errors: errors} ->
        cond do
          transient?(errors) -> :unreachable
          parameter_deleted?(errors) -> {:deleted, describe(errors)}
          true -> {:failed, describe(errors)}
        end
    end
  rescue
    error -> if transient?(error), do: :unreachable, else: {:failed, Exception.message(error)}
  catch
    # e.g. no connection checked out in time
    :exit, _reason -> :unreachable
    kind, reason -> {:failed, "#{kind}: #{inspect(reason, limit: 5)}"}
  end

  # The database refused a reading because its parameter is not there
  defp parameter_deleted?(errors) when is_list(errors),
    do: Enum.any?(errors, &parameter_deleted?/1)

  defp parameter_deleted?(%Ash.Error.Changes.InvalidAttribute{field: :parameter_id} = error),
    do: error.private_vars[:constraint_type] == :foreign_key

  defp parameter_deleted?(%{errors: errors}), do: parameter_deleted?(errors)
  defp parameter_deleted?(_error), do: false

  defp describe([error | _]), do: describe(error)
  defp describe(error) when is_exception(error), do: Exception.message(error)
  defp describe(error), do: inspect(error, limit: 5)

  defp transient?(error), do: SecantService.DBErrors.transient?(error)

  defp db_reachable? do
    match?({:ok, _}, SecantService.Repo.query("SELECT 1"))
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # Tests swap in a failing insert (`:insert_readings`) and shorten the
  # retry delay (`:writer_retry_delay`) and buffer (`:writer_max_buffered_weight`).
  defp inserter, do: config(:insert_readings, &SecNodes.insert_readings/1)
  defp config(key, default), do: Application.get_env(:secant_service, key, default)

  # {module_name, parameter_name} => parameter
  defp build_parameter_cache(node_uuid) do
    parameters = SecNodes.parameters_of_node!(node_uuid)
    Map.new(parameters, &{{&1.module.name, &1.name}, &1})
  end

  # parameter_id => fingerprint of its newest stored reading. If this fails
  # the writer still starts: a few repeats stored beat recording nothing.
  defp load_last_readings(parameters) do
    parameters
    |> Map.values()
    |> Enum.map(& &1.id)
    |> SecNodes.latest_readings()
    |> Map.new(fn {id, reading} -> {id, Storage.fingerprint(reading)} end)
  rescue
    error ->
      Logger.error("Could not load the last readings, repeats may be stored: #{inspect(error)}")
      %{}
  end
end
