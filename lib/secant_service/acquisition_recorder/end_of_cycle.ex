defmodule SecantService.AcquisitionRecorder.EndOfCycle do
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
  Records acquisition data at the end of each cycle for controllers whose
  channels do not all support `_get_data_since` (`get_data` / `_get_data`
  fetching).

  One process per session (only started when the node has at least one
  non-incremental recordable controller), supervised by
  `SecantService.AcquisitionRecorder`.

  ## Cycles

  A controller's `status` value updates drive its cycles:

    * a cycle opens when the status enters BUSY (300–399) from outside it,
      unless the new code is Preparing (340–349): `prepare` is not a cycle;
    * an open cycle ends at the first status outside BUSY that isn't
      Prepared (150–159, 250–259, 450–459). `hold` leaves the controller
      Prepared, so a held cycle stays open and a later `go` continues it.

  ## Fetching

  An ended cycle is `:pending` until its data is fetched. A fetch runs in a
  linked task, one at a time, while the node is connected and active under
  this session's uuid, the controller's status is known and not BUSY, and the
  cycle's rows are written. The task calls `get_data` (or `_get_data`) on
  each channel in turn, retrying a failed channel twice (after
  #{div(hd(@retry_delays), 1000)} s and #{div(List.last(@retry_delays), 1000)} s).

  A controller's status is known once the node sent it on the current
  connection. Activating a node sends the statuses before the node is reported
  active, so after a pause they are known by then.

  Once every channel is fetched, the task asks this process whether it may
  store it (`{:may_store, ...}`). If the controller entered BUSY meanwhile,
  the task is stopped and its cycle is marked done without data. A task
  allowed to store finishes even if the node disconnects.
  """
  use GenServer
  require Logger

  alias SecantService.Acquisition
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.Common
  alias SecantService.ClientNode
  alias SecantService.DBErrors
  alias SecantService.SecNodes
  alias SecantService.Topics

  @client_pubsub :secant_client_pubsub

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)

  def child_spec(arg) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [arg]},
      shutdown: @stop_budget + 3_000
    }
  end

  # -- init ------------------------------------------------------------------------

  @impl true
  def init({node_db, controllers, incremental_names}) do
    init_controllers(node_db, controllers, MapSet.new(incremental_names))
  end

  def init(node_db) do
    {incremental, end_of_cycle} =
      node_db
      |> modules()
      |> Acquisition.recordable_controllers()
      |> Enum.split_with(fn {_mod, channels} -> Acquisition.incremental?(channels) end)

    incremental_names = MapSet.new(incremental, fn {mod, _} -> mod.name end)
    init_controllers(node_db, end_of_cycle, incremental_names)
  end

  defp init_controllers(_node_db, [], _incremental_names), do: :ignore

  defp init_controllers(node_db, controllers, incremental_names) do
    Process.flag(:trap_exit, true)
    Phoenix.PubSub.subscribe(@client_pubsub, "state_change")
    Phoenix.PubSub.subscribe(@client_pubsub, "descriptive_data_change")
    Phoenix.PubSub.subscribe(@client_pubsub, "secop_conn_state")
    Phoenix.PubSub.subscribe(@client_pubsub, Topics.value_update(node_db.node_id))

    state = %{
      node_id: node_db.node_id,
      uuid: node_db.uuid,
      equipment_id: Map.get(node_db, :equipment_id),
      address: Topics.node_address(node_db.node_id),
      controllers:
        Map.new(controllers, fn {module, channels} ->
          {module.name,
           %{
             channels: channels,
             status: nil,
             status_text: nil,
             status_at: nil,
             open: nil
           }}
        end),
      # controllers owned by Incremental processes on this node (left alone on settle)
      incremental_names: incremental_names,
      pending: [],
      node: nil,
      monitor: nil,
      possible_since: nil,
      possible_since_mono: nil,
      started?: false,
      statuses_missed?: false,
      settle_retry: nil,
      fetch: nil,
      writes: [],
      in_flight: nil,
      retry_pending?: false
    }

    {:ok, state, {:continue, :start}}
  end

  defp modules(%{modules: modules}) when is_list(modules), do: modules
  defp modules(_node_db), do: []

  @impl true
  def handle_continue(:start, state) do
    {:noreply, state |> Common.snapshot(&put_node/2) |> settle() |> run()}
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
          status(state, module, code, text, Common.at(qualifiers))

        _ ->
          state
      end

    {:noreply, run(state)}
  end

  def handle_info({:value_update, _module, _param, _report}, state), do: {:noreply, state}

  def handle_info({report, address, node_state}, %{address: address} = state)
      when report in [:state_change, :description_change] do
    node = ClientNode.from_state(node_state)
    {:noreply, state |> put_node(node) |> Common.monitor() |> run()}
  end

  def handle_info({report, _other, _}, state)
      when report in [:state_change, :description_change],
      do: {:noreply, state}

  def handle_info({:conn_state, address, active}, %{address: address, node: %{} = node} = state),
    do: {:noreply, state |> put_node(%{node | active: active}) |> run()}

  def handle_info({:conn_state, _address, _active}, state), do: {:noreply, state}

  def handle_info(
        {:may_store, pid, cycle_id},
        %{fetch: %{task: %{pid: pid}, cycle: %{id: cycle_id}}} = state
      ) do
    send(pid, {:may_store, cycle_id, true})
    {:noreply, put_in(state.fetch.granted?, true)}
  end

  def handle_info({:may_store, pid, cycle_id}, state) do
    send(pid, {:may_store, cycle_id, false})
    {:noreply, state}
  end

  def handle_info(:settle, state), do: {:noreply, state |> settle() |> run()}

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
    deadline = System.monotonic_time(:millisecond) + @stop_budget
    state |> drain(deadline) |> stop_fetch(deadline) |> drain(deadline)
    :ok
  end

  defp stop_fetch(%{fetch: %{granted?: true, task: task}} = state, deadline) do
    case Task.yield(task, Common.remaining(deadline)) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> fetched(state, result)
      _ -> %{state | fetch: nil}
    end
  end

  defp stop_fetch(%{fetch: %{task: task}} = state, _deadline) do
    Task.shutdown(task, :brutal_kill)
    %{state | fetch: nil}
  end

  defp stop_fetch(state, _deadline), do: state

  # -- the node ---------------------------------------------------------------------

  defp put_node(state, node) do
    was = state
    was? = Common.possible?(was)
    state = %{state | node: node}
    now? = Common.possible?(state)
    state = if Common.forget_statuses?(was, state), do: forget_statuses(state), else: state

    cond do
      now? and not was? ->
        %{
          state
          | possible_since: DateTime.utc_now(),
            possible_since_mono: System.monotonic_time(:millisecond)
        }
        |> read_missed_statuses()

      was? and not now? ->
        state = cancel_fetch(state)

        %{
          state
          | pending: Enum.map(state.pending, &%{&1 | catch_up: true}),
            controllers: Map.new(state.controllers, fn {name, c} -> {name, catch_up_open(c)} end)
        }

      true ->
        state
    end
  end

  defp forget_statuses(state) do
    controllers =
      Map.new(state.controllers, fn {name, c} ->
        {name, %{c | status: nil, status_text: nil, status_at: nil}}
      end)

    %{state | controllers: controllers, statuses_missed?: false}
  end

  defp read_missed_statuses(%{statuses_missed?: true} = state) do
    unknown = for {name, %{status: nil}} <- state.controllers, do: name

    state.node_id
    |> Common.current_statuses(unknown)
    |> Enum.reduce(%{state | statuses_missed?: false}, fn {module, {code, text, at}}, acc ->
      status(acc, module, code, text, at)
    end)
  end

  defp read_missed_statuses(state), do: state

  defp catch_up_open(%{open: %{} = open} = c), do: %{c | open: %{open | catch_up: true}}
  defp catch_up_open(c), do: c

  # -- settling at start ------------------------------------------------------------

  defp settle(state) do
    case Common.read_unfinished(state.uuid) do
      {:ok, records} ->
        # leave incremental controllers' cycles to their own processes
        records =
          Enum.reject(records, &MapSet.member?(state.incremental_names, &1.controller))

        settled(state, records)

      {:error, error} ->
        if Common.retry_read?(error) do
          delay = Common.next_settle_retry(state.settle_retry)

          Logger.warning(
            "Could not read the acquisition cycles of #{state.uuid}, trying again in " <>
              "#{delay} ms: " <> inspect(error, limit: 5)
          )

          Process.send_after(self(), :settle, delay)
          %{state | settle_retry: delay}
        else
          Logger.error(
            "Could not read the acquisition cycles of #{state.uuid}, recording them without: " <>
              inspect(error, limit: 5)
          )

          settled(state, [])
        end
    end
  end

  defp settled(state, records) do
    statuses = Common.known_statuses(state, Map.keys(state.controllers))

    state =
      Enum.reduce(statuses, state, fn {module, {code, text, at}}, acc ->
        put_in(acc.controllers[module], %{
          acc.controllers[module]
          | status: code,
            status_text: text,
            status_at: at
        })
      end)

    latest =
      records
      |> Enum.group_by(& &1.controller)
      |> Map.new(fn {module, rs} -> {module, Common.latest_record(rs).id} end)

    {kept, stale} = Enum.split_with(records, &(latest[&1.controller] == &1.id))

    state = Enum.reduce(stale, state, &finish_without_data(&2, from_record(&1)))
    state = Enum.reduce(kept, state, &adopt/2)

    Common.register_ready(state.uuid, Map.keys(state.controllers))

    %{
      state
      | started?: true,
        settle_retry: nil,
        statuses_missed?: Common.statuses_missed?(state)
    }
    |> open_busy_controllers()
  end

  defp adopt(%{controller: module} = record, %{controllers: controllers} = state)
       when is_map_key(controllers, module) do
    cycle = from_record(record)
    %{status: code, status_text: text, status_at: at} = controllers[module]
    running? = code == nil or Common.busy?(code) or Common.prepared?(code)

    case record.state do
      :open when running? ->
        put_in(state.controllers[module].open, %{cycle | catch_up: true})

      :open ->
        state
        |> put_in([:controllers, module, :open], cycle)
        |> close(module, code, text, at, catch_up: true)

      :pending ->
        %{state | pending: state.pending ++ [%{cycle | catch_up: true}]}
        |> supersede_if_busy(module, code)
    end
  end

  defp adopt(record, state) do
    finish_without_data(state, from_record(record))
  end

  defp supersede_if_busy(state, module, code) do
    if Common.busy?(code) and not Common.preparing?(code),
      do: supersede(state, module),
      else: state
  end

  defp open_busy_controllers(state) do
    Enum.reduce(state.controllers, state, fn {module, c}, acc ->
      if c.open == nil and Common.busy?(c.status) and not Common.preparing?(c.status),
        do: open(acc, module, c.status_at),
        else: acc
    end)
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
    # of the session that follows this one
    if Common.other_session?(state),
      do: state,
      else: put_status(state, module, code, text, at)
  end

  defp put_status(state, module, code, text, at) do
    c = state.controllers[module]

    if c.status == code do
      put_in(state.controllers[module], %{c | status_text: text, status_at: at})
    else
      state =
        put_in(state.controllers[module], %{c | status: code, status_text: text, status_at: at})

      cond do
        c.open == nil and Common.busy?(code) and not Common.preparing?(code) ->
          state |> supersede(module) |> open(module, at)

        c.open != nil and not Common.busy?(code) and not Common.prepared?(code) ->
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

    catch_up =
      cycle.catch_up or Keyword.get(opts, :catch_up, false) or not Common.possible?(state) or
        resent?(state, at)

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

  defp resent?(%{possible_since: since, possible_since_mono: mono}, at) when since != nil do
    System.monotonic_time(:millisecond) - mono < @resend_window and
      DateTime.compare(at, since) == :lt
  end

  defp resent?(_state, _at), do: false

  defp supersede(state, module) do
    state =
      case state.fetch do
        %{cycle: %{controller: ^module}, granted?: false} = fetch ->
          Task.shutdown(fetch.task, :brutal_kill)
          %{state | fetch: nil}

        _ ->
          state
      end

    {gone, kept} = Enum.split_with(state.pending, &(&1.controller == module))
    fetching = get_in(state.fetch || %{}, [:cycle, :id])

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
        catch_up: cycle.catch_up,
        acquisition: nil,
        sample_count: nil
      },
      extra
    )
  end

  # -- fetching ---------------------------------------------------------------------

  defp run(state), do: state |> maybe_fetch() |> flush()

  defp maybe_fetch(%{fetch: nil, writes: [], in_flight: nil, pending: [_ | _]} = state) do
    case Enum.find(state.pending, &fetchable?(state, &1)) do
      nil -> state
      cycle -> start_fetch(state, cycle)
    end
  end

  defp maybe_fetch(state), do: state

  defp fetchable?(state, cycle) do
    code = state.controllers[cycle.controller].status
    Common.possible?(state) and code != nil and not Common.busy?(code)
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
    %{state | fetch: %{task: task, cycle: cycle, granted?: false}}
  end

  defp cancel_fetch(%{fetch: %{granted?: false, task: task}} = state) do
    Task.shutdown(task, :brutal_kill)
    %{state | fetch: nil}
  end

  defp cancel_fetch(state), do: state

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

      :crashed ->
        state
        |> drop_pending(cycle)
        |> enqueue(row(state, cycle, :done, %{complete: false, sample_count: nil}))
    end
  end

  @doc false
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

    {result, _bytes} = Common.measure(ctx.equipment_id, channel, fn -> attempt(ctx, channel) end)

    case {result, later} do
      {{:ok, _} = ok, _} ->
        ok

      {{:error, reason}, []} ->
        Logger.warning(
          "No data from #{channel.channel}:#{channel.command} for cycle #{ctx.cycle.id}: " <>
            Common.describe(reason)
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

  defp store(ctx, results) do
    deadline = System.monotonic_time(:millisecond) + @store_budget
    fetched = for {channel, {:ok, data}} <- results, do: {channel, data}
    stride = Common.common_stride(Enum.map(fetched, fn {_channel, data} -> data.len end))

    stored =
      for {channel, data} <- fetched,
          row = Common.channel_row(ctx.cycle.id, channel, data, stride),
          :ok == Common.store_row(row, deadline),
          do: {channel, row}

    {:stored, Common.summary(ctx.channels, stored, true)}
  end

  defp get_data do
    Application.get_env(:secant_service, :acquisition_get_data, fn node_id, channel, command ->
      SecantClient.NodeStatem.execute_command(node_id, channel, command)
    end)
  end

  defp retry_delays,
    do: Application.get_env(:secant_service, :acquisition_retry_delays, @retry_delays)

  # -- writing cycle rows -----------------------------------------------------------

  defp enqueue(state, %{id: id} = row) do
    writes =
      if Enum.any?(state.writes, &(&1.id == id)),
        do: Enum.map(state.writes, &if(&1.id == id, do: row, else: &1)),
        else: state.writes ++ [row]

    %{state | writes: writes}
  end

  defp flush(%{in_flight: nil, retry_pending?: false, writes: [row | _]} = state) do
    task = Task.async(fn -> Common.safely(fn -> SecNodes.record_acquisition_cycle(row) end) end)
    %{state | in_flight: %{task: task, row: row}}
  end

  defp flush(state), do: state

  defp written(%{in_flight: %{row: row}} = state, result) do
    state = %{state | in_flight: nil}

    case result do
      {:ok, _} ->
        Common.broadcast(state.uuid, row.id)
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

  defp done_writing(%{writes: [row | rest]} = state, row), do: %{state | writes: rest}
  defp done_writing(state, _row), do: state

  defp drain(state, deadline) do
    state
    |> drain_in_flight(deadline)
    |> Enum.each(fn row ->
      task = Task.async(fn -> Common.safely(fn -> SecNodes.record_acquisition_cycle(row) end) end)
      Task.yield(task, Common.remaining(deadline)) || Task.shutdown(task, :brutal_kill)
    end)

    %{state | writes: [], in_flight: nil}
  end

  defp drain_in_flight(%{in_flight: %{task: task, row: row}} = state, deadline) do
    case Task.yield(task, Common.remaining(deadline)) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _}} -> done_writing(state, row).writes
      _ -> state.writes
    end
  end

  defp drain_in_flight(state, _deadline), do: state.writes
end
