defmodule SecantService.AcquisitionRecorder do
  @retry_delays [5_000, 30_000]
  @write_retry 5_000
  # how long a fetch task waits for leave to store
  @may_store_timeout 60_000
  # how long storing may wait for the database to come back
  @store_budget 600_000
  @stop_budget 5_000
  # a node resends its values this soon after it is activated again
  @resend_window 10_000

  @moduledoc """
  Records the full data of a session's acquisition channels: at the end of
  every acquisition cycle, it calls `get_data` once on each recordable
  channel (`SecantService.Acquisition.recordable_channels/2`) and stores the
  results as `SecantService.SecNodes.AcquisitionCycle` and
  `SecantService.SecNodes.AcquisitionChannelData`. One per session, the last
  child of `SecantService.NodeServices`; a node without recordable channels
  has none (`init/1` returns `:ignore`). Sessions opened from the database
  have no services, so nothing is ever fetched for them.

  ## Cycles

  A controller's `status` value updates drive its cycles:

    * a cycle opens when the status enters BUSY (300–399) from outside it,
      unless the new code is Preparing (340–349): `prepare` is not a cycle;
    * an open cycle ends at the first status outside BUSY that isn't
      Prepared (150–159, 250–259, 450–459). `hold` leaves the controller
      Prepared, so a held cycle stays open and a later `go` continues it.

  Start and end times are the status readings' timestamps (the `t`
  qualifier, the node's clock), so cycles line up with the readings. A
  repeated status with an unchanged code is ignored.

  ## Fetching

  An ended cycle is `:pending` until its data is fetched. A fetch runs in a
  linked task, one at a time, while the node is connected and active under
  this session's uuid, the controller is not BUSY, and the cycle's rows are
  written. The task calls `get_data` (or `_get_data`, see
  `SecantService.Acquisition`) on each channel in turn, with the client's
  command timeout, retrying a failed channel twice (after
  #{div(hd(@retry_delays), 1000)} s and #{div(List.last(@retry_delays), 1000)} s). A channel that fails every time is
  left out, and the cycle is incomplete.

  The packed data of the cycle stays in the task until every channel is
  fetched. The task then asks this process whether it may store it. The
  answer is no once the controller entered BUSY again after the cycle ended:
  the node clears its buffers at `go`, so the data may belong to the new
  cycle. The parser broadcasts a value update to this process before it
  hands a later `done` reply to the state machine, so a BUSY status the node
  sent before its reply is always handled before the question. Such a cycle,
  like any pending cycle a new cycle overtakes, is marked done without data.

  Storing waits for the database (#{div(@store_budget, 60_000)} min at most,
  `SecantService.DBErrors`). Then the cycle is done, with `complete`,
  `truncated` (a channel's length reached its declared `maxlen`),
  `sample_count` (the common length of its one-dimensional channels) and
  `data_bytes`.

  ## Catch-up

  At start, the session's unfinished cycles are read back and settled
  against the controllers' current status (`NodeValues`): an open cycle of a
  controller no longer BUSY ends at that status reading, a pending one of a
  BUSY controller is done without data, and a BUSY controller without an
  open cycle gets one. A pending cycle found at start, one that was pending
  while the node was not recordable, and one that ended before the node
  last became recordable is fetched as a catch-up (`catch_up`). The last is
  a status the node resends with its original timestamp when activated
  again: an end stamped before recording became possible that arrives
  within #{div(@resend_window, 1000)} s after it (so a node clock running
  behind doesn't make live ends look like catch-ups).

  ## Writing

  Cycle rows are written whole, by upsert, in order, by one linked task at
  a time; a write that fails because the database can't be reached is
  retried. After each write, `{:acquisition_cycle, uuid, cycle_id}` is
  broadcast on `SecantService.Topics.acquisition_cycles/1`.

  Telemetry: `[:secant_service, :acquisition_recorder, :fetch]` per
  `get_data` attempt, with `duration` (native units) and `bytes` (of the
  stored form), metadata `equipment_id`, `channel` and `result` (`:ok`,
  `:timeout` or `:error`).

  For tests, `:acquisition_get_data` (a function of node id, channel and
  command returning the client's reply), `:acquisition_retry_delays` and
  `:acquisition_store_channel` can be swapped through the application
  environment.
  """
  use GenServer
  require Logger

  alias SecantService.Acquisition
  alias SecantService.AcquisitionData.Decode
  alias SecantService.DBErrors
  alias SecantService.NodeValues
  alias SecantService.SecNodes
  alias SecantService.Topics

  @client_pubsub :secant_client_pubsub

  def start_link(node_db), do: GenServer.start_link(__MODULE__, node_db)

  def child_spec(node_db) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [node_db]},
      shutdown: @stop_budget + 3_000
    }
  end

  # -- status codes --------------------------------------------------------------

  @doc false
  def busy?(code), do: is_integer(code) and code >= 300 and code < 400
  @doc false
  def preparing?(code), do: is_integer(code) and code >= 340 and code < 350

  @doc false
  def prepared?(code),
    do:
      is_integer(code) and rem(code, 100) >= 50 and rem(code, 100) < 60 and
        div(code, 100) in [1, 2, 4]

  # -- init ------------------------------------------------------------------------

  @impl true
  def init(node_db) do
    case Acquisition.recordable_controllers(modules(node_db)) do
      [] ->
        :ignore

      controllers ->
        Process.flag(:trap_exit, true)

        state = %{
          node_id: node_db.node_id,
          uuid: node_db.uuid,
          equipment_id: Map.get(node_db, :equipment_id),
          address: Topics.node_address(node_db.node_id),
          controllers:
            Map.new(controllers, fn {module, channels} ->
              {module.name,
               %{channels: channels, status: nil, status_text: nil, status_at: nil, open: nil}}
            end),
          # ended cycles waiting for their data, oldest first
          pending: [],
          node: nil,
          monitor: nil,
          # when recording last became possible: wall clock, monotonic ms
          possible_since: nil,
          possible_since_mono: nil,
          started?: false,
          fetch: nil,
          writes: [],
          in_flight: nil,
          retry_pending?: false
        }

        {:ok, state, {:continue, :start}}
    end
  end

  defp modules(%{modules: modules}) when is_list(modules), do: modules
  defp modules(_node_db), do: []

  @impl true
  def handle_continue(:start, state) do
    Phoenix.PubSub.subscribe(@client_pubsub, "state_change")
    Phoenix.PubSub.subscribe(@client_pubsub, "secop_conn_state")
    Phoenix.PubSub.subscribe(@client_pubsub, Topics.value_update(state.node_id))

    {:noreply, state |> snapshot() |> settle() |> run()}
  end

  # -- messages ----------------------------------------------------------------------

  @impl true
  def handle_info(
        {:value_update, module, "status", [value | rest]},
        %{controllers: controllers} = state
      )
      when is_map_key(controllers, module) do
    qualifiers = List.first(rest) || %{}

    state =
      case value do
        [code, text | _] when is_integer(code) ->
          status(state, module, code, text, at(qualifiers))

        _ ->
          state
      end

    {:noreply, run(state)}
  end

  def handle_info({:value_update, _module, _param, _report}, state), do: {:noreply, state}

  def handle_info({:state_change, address, node_state}, %{address: address} = state) do
    node = %{state: node_state.state, active: node_state.active, uuid: node_state.uuid}
    {:noreply, state |> put_node(node) |> monitor() |> run()}
  end

  def handle_info({:state_change, _other, _}, state), do: {:noreply, state}

  def handle_info({:conn_state, address, active}, %{address: address, node: %{} = node} = state),
    do: {:noreply, state |> put_node(%{node | active: active}) |> run()}

  def handle_info({:conn_state, _address, _active}, state), do: {:noreply, state}

  # the fetch task asks whether it may store what it fetched
  def handle_info({:may_store, pid, cycle_id}, state) do
    may? = match?(%{cycle: %{id: ^cycle_id}, superseded?: false}, state.fetch)
    send(pid, {:may_store, cycle_id, may?})
    {:noreply, state}
  end

  def handle_info({ref, result}, %{fetch: %{task: %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> fetched(result) |> run()}
  end

  def handle_info({ref, result}, %{in_flight: %{task: %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> written(result) |> run()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{fetch: %{task: %{ref: ref}}} = state) do
    Logger.error("Fetching acquisition data of #{state.uuid} crashed: #{inspect(reason)}")
    {:noreply, state |> fetched(:crashed) |> run()}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, reason},
        %{in_flight: %{task: %{ref: ref}}} = state
      ) do
    Logger.warning("Writing an acquisition cycle crashed: #{inspect(reason)}")
    {:noreply, %{state | in_flight: nil} |> run()}
  end

  # the node's state machine died: no connection
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{monitor: ref} = state) do
    node = state.node && %{state.node | state: :disconnected}
    {:noreply, %{state | monitor: nil} |> put_node(node) |> run()}
  end

  def handle_info(:retry_write, state), do: {:noreply, %{state | retry_pending?: false} |> run()}

  # exits of finished tasks (linked; we trap exits)
  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    # an unfinished fetch leaves its cycle pending, for a catch-up
    if state.fetch, do: Task.shutdown(state.fetch.task, :brutal_kill)
    drain(state)
    :ok
  end

  # -- the node ---------------------------------------------------------------------

  defp snapshot(%{node: nil} = state) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, state.node_id) do
      [{pid, _}] ->
        case get_state(pid) do
          {:ok, node_state} ->
            node = %{state: node_state.state, active: node_state.active, uuid: node_state.uuid}
            %{state | monitor: Process.monitor(pid)} |> put_node(node)

          :error ->
            state
        end

      [] ->
        state
    end
  end

  defp snapshot(state), do: state

  defp get_state(pid) do
    case :gen_statem.call(pid, :get_state, 5_000) do
      {:ok, node_state} -> {:ok, node_state}
      _ -> :error
    end
  catch
    :exit, _ -> :error
  end

  defp monitor(%{monitor: nil} = state) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, state.node_id) do
      [{pid, _}] -> %{state | monitor: Process.monitor(pid)}
      [] -> state
    end
  end

  defp monitor(state), do: state

  # Recording becoming possible starts the catch-up window; becoming
  # impossible cancels a fetch, whose cycle stays pending for a catch-up.
  defp put_node(state, node) do
    was? = possible?(state)
    state = %{state | node: node}
    now? = possible?(state)

    cond do
      now? and not was? ->
        %{
          state
          | possible_since: DateTime.utc_now(),
            possible_since_mono: System.monotonic_time(:millisecond)
        }

      was? and not now? ->
        state = cancel_fetch(state)
        %{state | pending: Enum.map(state.pending, &%{&1 | catch_up: true})}

      true ->
        state
    end
  end

  defp possible?(%{node: %{state: :initialized, active: true, uuid: uuid}, uuid: uuid}), do: true
  defp possible?(_state), do: false

  # -- settling at start ------------------------------------------------------------

  defp settle(state) do
    case read_unfinished(state.uuid) do
      {:ok, cycles} ->
        statuses = current_statuses(state)

        state =
          Enum.reduce(statuses, state, fn {module, {code, text, at}}, acc ->
            put_in(acc.controllers[module], %{
              acc.controllers[module]
              | status: code,
                status_text: text,
                status_at: at
            })
          end)

        state = Enum.reduce(cycles, state, &adopt/2)

        state
        |> Map.put(:started?, true)
        |> open_busy_controllers()

      {:error, error} ->
        Logger.warning(
          "Could not read the acquisition cycles of #{state.uuid}, recording them without: " <>
            inspect(error, limit: 5)
        )

        %{state | started?: true}
    end
  end

  defp adopt(%{controller: module} = record, %{controllers: controllers} = state)
       when is_map_key(controllers, module) do
    cycle = from_record(record)
    %{status: code, status_text: text, status_at: at} = controllers[module]
    running? = code == nil or busy?(code) or prepared?(code)

    case record.state do
      :open when running? ->
        put_in(state.controllers[module].open, cycle)

      :open ->
        state
        |> put_in([:controllers, module, :open], cycle)
        |> close(module, code, text, at, catch_up: true)

      :pending ->
        %{state | pending: state.pending ++ [%{cycle | catch_up: true}]}
        |> supersede_if_busy(module, code)
    end
  end

  # a cycle of a controller this description doesn't record any more
  defp adopt(record, state) do
    finish_without_data(state, from_record(record))
  end

  defp supersede_if_busy(state, module, code) do
    if busy?(code) and not preparing?(code), do: supersede(state, module), else: state
  end

  defp open_busy_controllers(state) do
    Enum.reduce(state.controllers, state, fn {module, c}, acc ->
      if c.open == nil and busy?(c.status) and not preparing?(c.status),
        do: open(acc, module, c.status_at),
        else: acc
    end)
  end

  defp current_statuses(state) do
    case NodeValues.get_values(state.node_id) do
      {:ok, values} when is_map(values) ->
        for module <- Map.keys(state.controllers),
            %{data_report: [[code, text | _] | rest]} <- [get_in(values, [module, "status"])],
            is_integer(code),
            into: %{},
            do: {module, {code, text, at(List.first(rest) || %{})}}

      _ ->
        %{}
    end
  end

  defp read_unfinished(uuid) do
    SecNodes.unfinished_acquisition_cycles(uuid)
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, reason}
  end

  defp from_record(record) do
    %{
      id: record.id,
      controller: record.controller,
      started_at: record.started_at,
      ended_at: record.ended_at,
      end_status_code: record.end_status_code,
      end_status_text: record.end_status_text,
      catch_up: record.catch_up
    }
  end

  # -- cycles -----------------------------------------------------------------------

  defp status(%{started?: false} = state, _module, _code, _text, _at), do: state

  defp status(state, module, code, text, at) do
    c = state.controllers[module]

    if c.status == code do
      put_in(state.controllers[module], %{c | status_text: text, status_at: at})
    else
      state =
        put_in(state.controllers[module], %{c | status: code, status_text: text, status_at: at})

      cond do
        c.open == nil and busy?(code) and not preparing?(code) ->
          state |> supersede(module) |> open(module, at)

        c.open != nil and not busy?(code) and not prepared?(code) ->
          close(state, module, code, text, at, [])

        true ->
          state
      end
    end
  end

  defp open(state, module, at) do
    cycle = %{
      id: Ecto.UUID.generate(),
      controller: module,
      started_at: at,
      ended_at: nil,
      end_status_code: nil,
      end_status_text: nil,
      catch_up: false
    }

    state
    |> put_in([:controllers, module, :open], cycle)
    |> enqueue(row(state, cycle, :open))
  end

  defp close(state, module, code, text, at, opts) do
    cycle = state.controllers[module].open

    catch_up = Keyword.get(opts, :catch_up, false) or not possible?(state) or resent?(state, at)

    cycle = %{
      cycle
      | ended_at: at,
        end_status_code: code,
        end_status_text: text,
        catch_up: catch_up
    }

    state
    |> put_in([:controllers, module, :open], nil)
    |> Map.update!(:pending, &(&1 ++ [cycle]))
    |> enqueue(row(state, cycle, :pending))
  end

  # a status stamped before recording became possible, arriving right after
  defp resent?(%{possible_since: since, possible_since_mono: mono}, at) when since != nil,
    do:
      System.monotonic_time(:millisecond) - mono < @resend_window and
        DateTime.compare(at, since) == :lt

  defp resent?(_state, _at), do: false

  # A new cycle of `module` started: the node cleared its buffers, so its
  # pending cycles get no data, and a fetch of one may not store.
  defp supersede(state, module) do
    {gone, kept} = Enum.split_with(state.pending, &(&1.controller == module))

    state =
      case state.fetch do
        %{cycle: %{controller: ^module}} = fetch -> %{state | fetch: %{fetch | superseded?: true}}
        _ -> state
      end

    fetching = state.fetch && state.fetch.cycle.id

    Enum.reduce(gone, %{state | pending: kept}, fn cycle, acc ->
      if cycle.id == fetching, do: acc, else: finish_without_data(acc, cycle)
    end)
  end

  defp finish_without_data(state, cycle) do
    Logger.warning(
      "Acquisition cycle #{cycle.id} of #{cycle.controller} got no data: " <>
        "a new cycle started before it could be fetched"
    )

    enqueue(state, row(state, cycle, :done, %{complete: false}))
  end

  defp row(state, cycle, cycle_state, extra \\ %{}) do
    Map.merge(
      %{
        id: cycle.id,
        sec_node_id: state.uuid,
        controller: cycle.controller,
        started_at: cycle.started_at,
        ended_at: cycle.ended_at,
        end_status_code: cycle.end_status_code,
        end_status_text: cycle.end_status_text,
        state: cycle_state,
        catch_up: cycle.catch_up
      },
      extra
    )
  end

  # the `t` qualifier (unix seconds), or now
  defp at(%{t: t}) when is_number(t), do: from_seconds(t)
  defp at(%{"t" => t}) when is_number(t), do: from_seconds(t)
  defp at(_qualifiers), do: DateTime.utc_now()

  defp from_seconds(t), do: DateTime.from_unix!(round(t * 1_000_000), :microsecond)

  # -- fetching ---------------------------------------------------------------------

  defp run(state), do: state |> maybe_fetch() |> flush()

  defp maybe_fetch(%{fetch: nil, writes: [], in_flight: nil, pending: [_ | _]} = state) do
    if possible?(state) do
      case Enum.find(state.pending, &fetchable?(state, &1)) do
        nil -> state
        cycle -> start_fetch(state, cycle)
      end
    else
      state
    end
  end

  defp maybe_fetch(state), do: state

  defp fetchable?(state, cycle) do
    code = state.controllers[cycle.controller].status
    code != nil and not busy?(code)
  end

  defp start_fetch(state, cycle) do
    ctx = %{
      recorder: self(),
      node_id: state.node_id,
      equipment_id: state.equipment_id,
      cycle: cycle,
      channels: state.controllers[cycle.controller].channels
    }

    task = Task.async(fn -> fetch_cycle(ctx) end)
    %{state | fetch: %{task: task, cycle: cycle, superseded?: false}}
  end

  defp cancel_fetch(%{fetch: nil} = state), do: state

  defp cancel_fetch(%{fetch: fetch} = state) do
    Task.shutdown(fetch.task, :brutal_kill)
    state = %{state | fetch: nil}

    if fetch.superseded?,
      do: finish_without_data(drop_pending(state, fetch.cycle), fetch.cycle),
      else: state
  end

  defp drop_pending(state, cycle),
    do: %{state | pending: Enum.reject(state.pending, &(&1.id == cycle.id))}

  defp fetched(%{fetch: %{cycle: cycle}} = state, result) do
    state = %{state | fetch: nil}

    case result do
      {:stored, summary} ->
        state
        |> drop_pending(cycle)
        |> enqueue(row(state, cycle, :done, summary))

      :superseded ->
        state |> drop_pending(cycle) |> finish_without_data(cycle)

      # a crash would crash again: the cycle is done without data
      :crashed ->
        state
        |> drop_pending(cycle)
        |> enqueue(row(state, cycle, :done, %{complete: false}))
    end
  end

  @doc false
  # Runs in the fetch task.
  def fetch_cycle(ctx) do
    results = Enum.map(ctx.channels, &{&1, fetch_channel(ctx, &1)})

    send(ctx.recorder, {:may_store, self(), ctx.cycle.id})

    receive do
      {:may_store, id, true} when id == ctx.cycle.id -> store(ctx, results)
      {:may_store, id, false} when id == ctx.cycle.id -> :superseded
    after
      @may_store_timeout -> :superseded
    end
  end

  defp fetch_channel(ctx, channel), do: fetch_channel(ctx, channel, [0 | retry_delays()])

  defp fetch_channel(ctx, channel, [delay | later]) do
    if delay > 0, do: Process.sleep(delay)

    started = System.monotonic_time()
    {result, bytes, outcome} = attempt(ctx, channel)

    :telemetry.execute(
      [:secant_service, :acquisition_recorder, :fetch],
      %{duration: System.monotonic_time() - started, bytes: bytes},
      %{equipment_id: ctx.equipment_id, channel: channel.channel, result: outcome}
    )

    case {result, later} do
      {{:ok, _} = ok, _} ->
        ok

      {{:error, reason}, []} ->
        Logger.warning(
          "No data from #{channel.channel}:#{channel.command} for cycle #{ctx.cycle.id}: " <>
            describe(reason)
        )

        {:error, reason}

      {{:error, _}, _} ->
        fetch_channel(ctx, channel, later)
    end
  end

  defp attempt(ctx, channel) do
    case get_data().(ctx.node_id, channel.channel, channel.command) do
      {:done, _module, _command, [value | _]} ->
        case Decode.normalise(channel.kind, channel.result, value) do
          {:ok, stored} -> {{:ok, stored}, byte_size(stored.data), :ok}
          {:error, reason} -> {{:error, {:unusable, reason}}, 0, :error}
        end

      {:error, :timeout} ->
        {{:error, :timeout}, 0, :timeout}

      other ->
        {{:error, other}, 0, :error}
    end
  end

  defp describe(:timeout), do: "no reply within the command timeout"
  defp describe({:unusable, reason}), do: "unusable result: #{reason}"
  defp describe(other), do: inspect(other, limit: 5)

  defp store(ctx, results) do
    deadline = System.monotonic_time(:millisecond) + @store_budget

    stored =
      for {channel, {:ok, data}} <- results,
          row = channel_row(ctx.cycle.id, channel, data),
          :ok == store_row(row, deadline),
          do: {channel, data, row}

    lengths = for {_channel, %{len: len}, _row} <- stored, do: len

    sample_count =
      case Enum.uniq(lengths) do
        [[n]] -> n
        _ -> nil
      end

    {:stored,
     %{
       complete: length(stored) == length(ctx.channels),
       truncated:
         Enum.any?(stored, fn {ch, data, _} -> Decode.truncated?(data.len, ch.result) end),
       sample_count: sample_count,
       data_bytes: stored |> Enum.map(fn {_, _, row} -> row.byte_size end) |> Enum.sum()
     }}
  end

  defp channel_row(cycle_id, channel, data) do
    {stride, thin} = Decode.thin(data) || {nil, nil}

    %{
      cycle_id: cycle_id,
      role: channel.role,
      channel: channel.channel,
      datainfo: channel.result,
      elementtype: data.elementtype,
      len: data.len,
      unit: channel.unit,
      data: data.data,
      thin: thin,
      thin_stride: stride,
      byte_size: byte_size(data.data) + byte_size(thin || <<>>)
    }
  end

  defp store_row(row, deadline, backoff \\ 1_000) do
    case safely(fn -> store_channel().(row) end) do
      {:ok, _} ->
        :ok

      {:error, error} ->
        if DBErrors.transient?(error) and System.monotonic_time(:millisecond) + backoff < deadline do
          Process.sleep(backoff)
          store_row(row, deadline, min(backoff * 2, 30_000))
        else
          Logger.error(
            "Could not store #{row.role} of acquisition cycle #{row.cycle_id}: " <>
              inspect(error, limit: 5)
          )

          :error
        end
    end
  end

  defp safely(fun) do
    fun.()
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, reason}
  end

  defp get_data do
    Application.get_env(:secant_service, :acquisition_get_data, fn node_id, channel, command ->
      SecantClient.NodeStatem.execute_command(node_id, channel, command)
    end)
  end

  defp store_channel,
    do:
      Application.get_env(
        :secant_service,
        :acquisition_store_channel,
        &SecNodes.store_acquisition_channel_data/1
      )

  defp retry_delays,
    do: Application.get_env(:secant_service, :acquisition_retry_delays, @retry_delays)

  # -- writing cycle rows -----------------------------------------------------------

  # a newer row of a cycle replaces its queued one in place
  defp enqueue(state, %{id: id} = row) do
    writes =
      if Enum.any?(state.writes, &(&1.id == id)),
        do: Enum.map(state.writes, &if(&1.id == id, do: row, else: &1)),
        else: state.writes ++ [row]

    %{state | writes: writes}
  end

  defp flush(%{in_flight: nil, retry_pending?: false, writes: [row | _]} = state) do
    task = Task.async(fn -> safely(fn -> SecNodes.record_acquisition_cycle(row) end) end)
    %{state | in_flight: %{task: task, row: row}}
  end

  defp flush(state), do: state

  defp written(%{in_flight: %{row: row}} = state, result) do
    state = %{state | in_flight: nil}

    case result do
      {:ok, _} ->
        broadcast(state, row.id)
        done_writing(state, row)

      {:error, error} ->
        if DBErrors.transient?(error) do
          Process.send_after(self(), :retry_write, @write_retry)
          %{state | retry_pending?: true}
        else
          Logger.error("Dropped an acquisition cycle change: #{inspect(error, limit: 5)}")
          done_writing(state, row)
        end
    end
  end

  # the head is written, unless a newer row of its cycle replaced it meanwhile
  defp done_writing(%{writes: [row | rest]} = state, row), do: %{state | writes: rest}
  defp done_writing(state, _row), do: state

  defp broadcast(state, cycle_id) do
    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      Topics.acquisition_cycles(state.uuid),
      {:acquisition_cycle, state.uuid, cycle_id}
    )
  end

  # On stop: the queued rows are written within the budget
  defp drain(state) do
    deadline = System.monotonic_time(:millisecond) + @stop_budget

    rows =
      case state.in_flight do
        %{task: task, row: row} ->
          remaining = max(deadline - System.monotonic_time(:millisecond), 0)

          case Task.yield(task, remaining) || Task.shutdown(task, :brutal_kill) do
            {:ok, {:ok, _}} -> done_writing(state, row).writes
            _ -> state.writes
          end

        nil ->
          state.writes
      end

    Enum.each(rows, fn row ->
      remaining = max(deadline - System.monotonic_time(:millisecond), 0)
      task = Task.async(fn -> safely(fn -> SecNodes.record_acquisition_cycle(row) end) end)
      Task.yield(task, remaining) || Task.shutdown(task, :brutal_kill)
    end)
  end
end
