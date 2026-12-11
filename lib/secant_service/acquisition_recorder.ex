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
  # reading the unfinished cycles at start again, first after 1 s, at most every 30 s
  @settle_retry 1_000
  @settle_retry_max 30_000
  # how often channels with `_get_data_since` are fetched while a cycle runs
  @poll_interval 2_000
  # polls of an ended cycle before it is finished without the missing data
  @poll_tries 3
  # late replies ignored per `_get_data_since` request
  @late_replies 3
  # how long a poll waits for the recorder to accept a cycle's first id
  @adopt_timeout 5_000

  @moduledoc """
  Records the full data of a session's acquisition channels: at the end of
  every acquisition cycle, it calls `get_data` once on each recordable
  channel (`SecantService.Acquisition.recordable_channels/2`), or fetches
  their data in parts while the cycle runs (see below), and stores the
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
  fetched. The task then asks this process whether it may store it. Once the
  controller enters BUSY again before that answer, the node has cleared its
  buffers at `go`, so the task is stopped at once (no `get_data` is sent
  during the new cycle) and its cycle, like any pending cycle a new cycle
  overtakes, is marked done without data. The parser broadcasts a value
  update to this process before it hands a later `done` reply to the state
  machine, so a BUSY status the node sent before its reply is always handled
  before the question. A task allowed to store finishes, even when the node
  disconnects: storing needs only the database.

  Storing waits for the database (#{div(@store_budget, 60_000)} min at most,
  `SecantService.DBErrors`). Then the cycle is done, with `complete`,
  `truncated` (a channel's length reached its declared `maxlen`),
  `sample_count` (the common length of its one-dimensional channels) and
  `data_bytes`.

  ## Fetching while a cycle runs

  A controller whose channels all have nodebook's `_get_data_since(start)`
  (`SecantService.Acquisition.incremental?/1`) is not fetched with
  `get_data`. Every #{div(@poll_interval, 1000)} s, and at once when its cycle
  ends, a poll task asks each channel of its open and ended cycles for the
  samples from the next index on, again at once while a reply was cut at the
  node's `_max_chunk`, and stores each reply as an
  `SecantService.SecNodes.AcquisitionChannelChunk`. Each reply carries the
  node's id of the acquisition (its start time; ids only grow), kept as the
  cycle's `acquisition` and on each chunk. A reply whose `start` is not the
  index asked for, or whose id is older, is a late one and is ignored. A
  late reply can't cross a reconnect, though: until a reply confirms a
  cycle's id after recording became possible again, an older id is another
  acquisition (a node restarted mid-run with its clock set back). A
  cycle takes its first id only when this process agrees: not once a newer
  cycle replaced it, not an id that is no newer than the controller's
  newest since recording last became possible or that another of its cycles
  has, and not one that started after the cycle ended (the id is the start
  time on the node's clock, the one the status timestamps use). The last
  check refuses a new `go`'s id even before its BUSY status arrives. A
  cycle given an id that started after it missed that BUSY (it stayed open
  through `prepare` and `go`): it ends at the id's time, and a cycle opens
  for the id (for an ended cycle, only if it is its controller's latest). The cycle's
  `sample_count` is the smallest index reached over its channels, so the
  cycle list shows it growing.

  A cycle is finalised once every channel has reported `complete` and given
  its last sample (a channel stays done when a later poll of it fails). An
  open cycle then ends at the controller's current status, unless that is
  still BUSY; once a channel is done, the node has ended the acquisition, and
  the cycle ends there too, so a failing channel can't keep it open.
  Entering Preparing polls at once: `prepare` during a run ends
  the acquisition without passing IDLE (the node reports it complete first),
  while nodebook reloading its queue mid-run passes Preparing within one
  acquisition. A newer acquisition id ends the cycle with the samples it has
  (`complete: false` unless every channel was done), and gets a cycle of its
  own if the ended one was its controller's latest. Id 0 (the node
  restarted) only ends it. Id 0 or a lower id forgets the controller's
  newest id. A new cycle opening,
  or an ended cycle still missing samples after #{@poll_tries} polls, also
  finalises it with what it has. Finalising joins each channel's chunks of
  the cycle's acquisition, cut at the shortest channel so the channels stay
  aligned, writes the done cycle row, and only then deletes the chunks.
  After a recorder restart the polls continue from the stored chunks, with
  their acquisition. When recording becomes possible again the controllers'
  statuses are forgotten until the node resends them (the client reports the
  node active first), and an unknown status counts as running.

  ## Catch-up

  At start, the session's unfinished cycles are read back (again, with
  backoff, while the database can't be reached) and settled against the controllers'
  current status (`NodeValues`). Only the newest unfinished cycle of a
  controller is kept (its open one, else the last recorded: start times are
  the node's clock, which may step back); an older one can't get data any
  more. An open cycle of a
  controller no longer BUSY ends at that status reading, a pending one of a
  BUSY controller is done without data, and a BUSY controller without an
  open cycle gets one. A pending cycle found at start, one that was pending
  or open while the node was not recordable (or open while the recorder was
  not running), and one that ended before the node last became recordable
  is fetched as a catch-up (`catch_up`): its data may belong to a newer
  acquisition another client started meanwhile. The last is
  a status the node resends with its original timestamp when activated
  again: an end stamped before recording became possible that arrives
  within #{div(@resend_window, 1000)} s after it. Outside that window a node
  clock running behind doesn't make live ends look like catch-ups; inside it,
  a live end stamped by a clock lagging more than the time since then is
  marked too (nothing in a status tells a resend from a live report).

  ## Writing

  Cycle rows are written whole, by upsert, in order, by one linked task at
  a time; a write that fails because the database can't be reached is
  retried. After each write, `{:acquisition_cycle, uuid, cycle_id}` is
  broadcast on `SecantService.Topics.acquisition_cycles/1`.

  Telemetry: `[:secant_service, :acquisition_recorder, :fetch]` per
  `get_data` attempt, with `duration` (native units) and `bytes` (of the
  stored form), metadata `equipment_id`, `channel` and `result` (`:ok`,
  `:timeout` or `:error`).

  Status timestamps that are no valid time (out of range) count as now.

  For tests, `:acquisition_get_data` (a function of node id, channel and
  command returning the client's reply), `:acquisition_get_data_since` (a
  function of node id, channel and start index), `:acquisition_poll_interval`
  (ms), `:acquisition_retry_delays`,
  `:acquisition_store_channel`, `:acquisition_read_unfinished` (a function
  of the session uuid) and `:acquisition_settle_retry` (ms) can be swapped
  through the application environment.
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
               %{
                 channels: channels,
                 incremental?: Acquisition.incremental?(channels),
                 # the newest acquisition id seen
                 acquisition: nil,
                 status: nil,
                 status_text: nil,
                 status_at: nil,
                 open: nil
               }}
            end),
          # ended cycles waiting for their data, oldest first
          pending: [],
          node: nil,
          monitor: nil,
          # when recording last became possible: wall clock, monotonic ms
          possible_since: nil,
          possible_since_mono: nil,
          started?: false,
          settle_retry: nil,
          fetch: nil,
          writes: [],
          in_flight: nil,
          retry_pending?: false,
          poll_due?: false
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

    if Enum.any?(state.controllers, fn {_, c} -> c.incremental? end), do: schedule_poll()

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

  # The fetch task asks whether it may store what it fetched. A superseded
  # task was stopped, so the running one may. A question of a stopped task
  # (still queued) is answered no, also when its cycle is fetched again.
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

  # The poll task asks whether a cycle may take an id; a question of a
  # stopped poll (still queued) is answered no.
  def handle_info(
        {:may_adopt, pid, cycle_id, id},
        %{fetch: %{kind: :poll, task: %{pid: pid}}} = state
      ) do
    {answer, state} = may_adopt(state, cycle_id, id)
    send(pid, {:may_adopt, cycle_id, id, answer})
    {:noreply, run(state)}
  end

  def handle_info({:may_adopt, pid, cycle_id, id}, state) do
    send(pid, {:may_adopt, cycle_id, id, false})
    {:noreply, state}
  end

  def handle_info(:poll, state) do
    schedule_poll()
    {:noreply, run(%{state | poll_due?: true})}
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
    # the queued rows first: a slow store must not use up their budget
    deadline = System.monotonic_time(:millisecond) + @stop_budget
    state |> drain(deadline) |> stop_fetch(deadline) |> drain(deadline)
    :ok
  end

  # A fetch storing its data may finish within what is left of the stop
  # budget, and its cycle is done; any other leaves its cycle pending, for a
  # catch-up.
  defp stop_fetch(%{fetch: %{granted?: true, task: task}} = state, deadline) do
    case Task.yield(task, remaining(deadline)) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> fetched(state, result)
      _ -> %{state | fetch: nil}
    end
  end

  defp stop_fetch(%{fetch: %{task: task}} = state, _deadline) do
    Task.shutdown(task, :brutal_kill)
    %{state | fetch: nil}
  end

  defp stop_fetch(state, _deadline), do: state

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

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
      # the node may have restarted with its clock set back: its ids
      # needn't be newer than the ones seen before, and a cycle's id holds
      # only once the node confirms it; the statuses are read again
      now? and not was? ->
        %{
          state
          | possible_since: DateTime.utc_now(),
            possible_since_mono: System.monotonic_time(:millisecond),
            controllers: Map.new(state.controllers, fn {name, c} -> {name, unconfirm(c)} end),
            pending: Enum.map(state.pending, &%{&1 | confirmed: false})
        }

      # what ends after this may belong to an acquisition started meanwhile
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

  defp catch_up_open(%{open: %{} = open} = c), do: %{c | open: %{open | catch_up: true}}
  defp catch_up_open(c), do: c

  defp possible?(%{node: %{state: :initialized, active: true, uuid: uuid}, uuid: uuid}), do: true
  defp possible?(_state), do: false

  # -- settling at start ------------------------------------------------------------

  defp settle(state) do
    case read_unfinished(state.uuid) do
      {:ok, records} ->
        settled(state, records)

      {:error, error} ->
        if retry_read?(error) do
          delay = next_settle_retry(state.settle_retry)

          Logger.warning(
            "Could not read the acquisition cycles of #{state.uuid}, trying again in " <>
              "#{delay} ms: " <> inspect(error, limit: 5)
          )

          Process.send_after(self(), :settle, delay)
          %{state | settle_retry: delay}
        else
          # it would fail again: record from now on, without the old cycles
          Logger.error(
            "Could not read the acquisition cycles of #{state.uuid}, recording them without: " <>
              inspect(error, limit: 5)
          )

          settled(state, [])
        end
    end
  end

  # an exit means a database process isn't there (yet)
  defp retry_read?({:exit, _reason}), do: true
  defp retry_read?(error), do: DBErrors.transient?(error)

  defp settled(state, records) do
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

    # a later cycle of a controller cleared its buffers: its open one, or the
    # last recorded (start times are the node's clock, which may step back)
    latest =
      records
      |> Enum.group_by(& &1.controller)
      |> Map.new(fn {module, rs} -> {module, latest_record(rs).id} end)

    {kept, stale} = Enum.split_with(records, &(latest[&1.controller] == &1.id))

    state = Enum.reduce(stale, state, &abandon(&2, from_record(&1)))
    state = Enum.reduce(kept, state, &adopt/2)

    %{state | started?: true, settle_retry: nil}
    |> open_busy_controllers()
  end

  defp latest_record(records),
    do:
      Enum.find(records, &(&1.state == :open)) ||
        Enum.max_by(records, & &1.inserted_at, DateTime)

  defp next_settle_retry(nil),
    do: Application.get_env(:secant_service, :acquisition_settle_retry, @settle_retry)

  defp next_settle_retry(last), do: min(last * 2, @settle_retry_max)

  defp adopt(%{controller: module} = record, %{controllers: controllers} = state)
       when is_map_key(controllers, module) do
    cycle = from_record(record)
    %{status: code, status_text: text, status_at: at} = controllers[module]
    running? = code == nil or busy?(code) or prepared?(code)

    case record.state do
      # statuses may have been missed while the recorder wasn't running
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
        do: open(acc, module, c.status_at, %{}),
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
    Application.get_env(
      :secant_service,
      :acquisition_read_unfinished,
      &SecNodes.unfinished_acquisition_cycles/1
    ).(uuid)
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  defp from_record(record) do
    cycle(%{
      id: record.id,
      controller: record.controller,
      started_at: record.started_at,
      ended_at: record.ended_at,
      end_status_code: record.end_status_code,
      end_status_text: record.end_status_text,
      catch_up: record.catch_up,
      acquisition: Map.get(record, :acquisition),
      sample_count: Map.get(record, :sample_count)
    })
  end

  # A cycle, with what the fetching of `_get_data_since` channels keeps:
  # the node's acquisition id, the next index of each role (nil: read the
  # stored chunks), whether the node confirmed that id since recording last
  # became possible, the roles the node has given every sample of, the polls
  # of an ended cycle not done yet, and whether it is to be finalised and
  # lost samples (its acquisition was replaced before every sample came).
  defp cycle(fields) do
    Map.merge(
      %{
        ended_at: nil,
        end_status_code: nil,
        end_status_text: nil,
        catch_up: false,
        acquisition: nil,
        sample_count: nil,
        pos: nil,
        confirmed: false,
        done: MapSet.new(),
        tries: 0,
        finalise: false,
        lost: false
      },
      fields
    )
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
          state |> supersede(module) |> open(module, at, %{})

        c.open != nil and not busy?(code) and not prepared?(code) ->
          close(state, module, code, text, at, [])

        # `prepare` during a run ends the node's acquisition (complete
        # before PREPARING), a queue reload mid-run doesn't: poll at once,
        # and the cycle ends here only if the node says it is complete
        c.open != nil and preparing?(code) and c.incremental? ->
          %{state | poll_due?: true}

        true ->
          state
      end
    end
  end

  defp open(state, module, at, fields) do
    cycle =
      cycle(Map.merge(%{id: Ecto.UUID.generate(), controller: module, started_at: at}, fields))

    state
    |> put_in([:controllers, module, :open], cycle)
    |> enqueue(row(state, cycle, :open))
  end

  defp close(state, module, code, text, at, opts) do
    cycle = state.controllers[module].open

    catch_up =
      cycle.catch_up or Keyword.get(opts, :catch_up, false) or not possible?(state) or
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
    |> ended(cycle)
  end

  # An incremental cycle that has every sample is finalised at once;
  # otherwise the rest is fetched at once.
  defp ended(state, cycle) do
    cond do
      not incremental?(state, cycle) -> state
      all_done?(state, cycle) -> update_pending(state, cycle.id, &%{&1 | finalise: true})
      true -> %{state | poll_due?: true}
    end
  end

  # a status stamped before recording became possible, arriving right after
  defp resent?(%{possible_since: since, possible_since_mono: mono}, at) when since != nil,
    do:
      System.monotonic_time(:millisecond) - mono < @resend_window and
        DateTime.compare(at, since) == :lt

  defp resent?(_state, _at), do: false

  # A new cycle of `module` started: the node cleared its buffers, so its
  # pending cycles get no data (or keep what was fetched while they ran),
  # and a fetch of one not yet allowed to store is stopped (no `get_data`
  # during the new cycle). One that is storing fetched everything before the
  # new cycle started, and finishes.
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
    # a poll has no cycle
    fetching = get_in(state.fetch || %{}, [:cycle, :id])

    Enum.reduce(gone, %{state | pending: kept}, fn cycle, acc ->
      if cycle.id == fetching, do: acc, else: abandon(acc, cycle)
    end)
  end

  # A cycle that can't get more data: one fetched while it ran is finalised
  # with what it has, any other is done without data.
  defp abandon(state, cycle) do
    if incremental?(state, cycle) do
      # an open one (left from before a restart) is ended in the database too
      %{state | pending: state.pending ++ [%{cycle | finalise: true}]}
      |> enqueue(row(state, cycle, :pending))
    else
      finish_without_data(state, cycle)
    end
  end

  defp incremental?(state, cycle),
    do: get_in(state.controllers, [cycle.controller, :incremental?]) == true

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
        # an incremental cycle whose id the node confirmed since recording
        # last became possible holds only its own acquisition's samples
        catch_up: cycle.catch_up and not cycle.confirmed,
        acquisition: cycle.acquisition,
        sample_count: cycle.sample_count
      },
      extra
    )
  end

  # the `t` qualifier (unix seconds), or now
  defp at(%{t: t}) when is_number(t), do: from_seconds(t)
  defp at(%{"t" => t}) when is_number(t), do: from_seconds(t)
  defp at(_qualifiers), do: DateTime.utc_now()

  # a `t` out of DateTime's range (a node's clock or unit gone wrong) is now
  defp from_seconds(t) do
    case DateTime.from_unix(round(t * 1_000_000), :microsecond) do
      {:ok, at} -> at
      {:error, _} -> DateTime.utc_now()
    end
  end

  # -- fetching ---------------------------------------------------------------------

  defp run(state), do: state |> maybe_fetch() |> maybe_poll() |> flush()

  # One task at a time talks to the node or joins chunks: a fetch at the end
  # of a cycle (`:fetch`), a poll of the `_get_data_since` channels
  # (`:poll`), or joining a cycle's chunks into its channel data
  # (`:finalise`). Each waits until the cycle rows are written.
  defp maybe_fetch(%{fetch: nil, writes: [], in_flight: nil, pending: [_ | _]} = state) do
    case Enum.find(state.pending, &fetchable?(state, &1)) do
      nil ->
        state

      cycle ->
        if incremental?(state, cycle),
          do: start_finalise(state, cycle),
          else: start_fetch(state, cycle)
    end
  end

  defp maybe_fetch(state), do: state

  # joining needs only the database
  defp fetchable?(state, cycle) do
    if incremental?(state, cycle) do
      cycle.finalise
    else
      code = state.controllers[cycle.controller].status
      possible?(state) and code != nil and not busy?(code)
    end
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
    %{state | fetch: %{kind: :fetch, task: task, cycle: cycle, granted?: false}}
  end

  # The node can't be recorded any more: a fetch or poll still talking to it
  # stops; a fetched cycle stays pending for a catch-up. One that is storing
  # needs only the database and finishes.
  defp cancel_fetch(%{fetch: %{granted?: false} = fetch} = state) do
    Task.shutdown(fetch.task, :brutal_kill)
    state = %{state | fetch: nil}
    if fetch.kind == :poll, do: forget_positions(state), else: state
  end

  defp cancel_fetch(state), do: state

  defp drop_pending(state, cycle),
    do: %{state | pending: Enum.reject(state.pending, &(&1.id == cycle.id))}

  defp fetched(%{fetch: %{kind: :poll}} = state, result) do
    state = %{state | fetch: nil}

    case result do
      results when is_list(results) -> Enum.reduce(results, state, &progress/2)
      # chunks it stored may be unknown here: read them again
      :crashed -> forget_positions(state)
    end
  end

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
        |> enqueue(row(state, cycle, :done, %{complete: false, sample_count: nil}))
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

    {result, _bytes} =
      measure(ctx, channel, fn -> attempt(ctx, channel) end)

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

  # runs a request, emitting the fetch telemetry; `fun` returns
  # {result, bytes, outcome}
  defp measure(ctx, channel, fun) do
    started = System.monotonic_time()
    {result, bytes, outcome} = fun.()

    :telemetry.execute(
      [:secant_service, :acquisition_recorder, :fetch],
      %{duration: System.monotonic_time() - started, bytes: bytes},
      %{equipment_id: ctx.equipment_id, channel: channel.channel, result: outcome}
    )

    {result, bytes}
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
    fetched = for {channel, {:ok, data}} <- results, do: {channel, data}
    stride = common_stride(Enum.map(fetched, fn {_channel, data} -> data.len end))

    stored =
      for {channel, data} <- fetched,
          row = channel_row(ctx.cycle.id, channel, data, stride),
          :ok == store_row(row, deadline),
          do: {channel, row}

    {:stored, summary(ctx, stored, true)}
  end

  # `whole?`: every stored channel holds all of its samples
  defp summary(ctx, stored, whole?) do
    sample_count =
      case stored |> Enum.map(fn {_channel, row} -> row.len end) |> Enum.uniq() do
        [[n]] -> n
        _ -> nil
      end

    %{
      complete: whole? and length(stored) == length(ctx.channels),
      truncated: Enum.any?(stored, fn {ch, row} -> Decode.truncated?(row.len, ch.result) end),
      sample_count: sample_count,
      data_bytes: stored |> Enum.map(fn {_, row} -> row.byte_size end) |> Enum.sum()
    }
  end

  # one stride for every one-dimensional channel of a cycle, so the thinned
  # copies keep the same indices even when the lengths differ
  defp common_stride(lens) do
    case for [n] <- lens, do: n do
      [] -> nil
      ns -> Decode.thin_stride(Enum.max(ns))
    end
  end

  defp channel_row(cycle_id, channel, data, stride) do
    {stride, thin} = Decode.thin(data, stride) || {nil, nil}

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

  defp store_row(row, deadline) do
    what = "store #{row.role} of acquisition cycle #{row.cycle_id}"

    case retrying(fn -> store_channel().(row) end, deadline, what) do
      {:ok, _} -> :ok
      :error -> :error
    end
  end

  # runs `fun` (returning {:ok, _} or {:error, _}) again while the database
  # can't be reached, until `deadline`
  defp retrying(fun, deadline, what, backoff \\ 1_000) do
    case safely(fun) do
      {:ok, _} = ok ->
        ok

      {:error, error} ->
        if DBErrors.transient?(error) and System.monotonic_time(:millisecond) + backoff < deadline do
          Process.sleep(backoff)
          retrying(fun, deadline, what, min(backoff * 2, 30_000))
        else
          Logger.error("Could not #{what}: " <> inspect(error, limit: 5))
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

  # -- fetching while a cycle runs (`_get_data_since`) --------------------------------

  defp schedule_poll,
    do:
      Process.send_after(
        self(),
        :poll,
        Application.get_env(:secant_service, :acquisition_poll_interval, @poll_interval)
      )

  defp maybe_poll(%{poll_due?: true, fetch: nil, writes: [], in_flight: nil} = state) do
    state = %{state | poll_due?: false}

    case poll_targets(state) do
      [_ | _] = targets -> if possible?(state), do: start_poll(state, targets), else: state
      [] -> state
    end
  end

  defp maybe_poll(state), do: state

  # the open cycles of incremental controllers, and their ended cycles not
  # yet to be finalised
  defp poll_targets(state) do
    open = for {_m, %{incremental?: true, open: %{} = cycle}} <- state.controllers, do: cycle

    pending =
      for cycle <- state.pending, incremental?(state, cycle), not cycle.finalise, do: cycle

    Enum.map(open ++ pending, fn cycle ->
      %{
        id: cycle.id,
        acquisition: cycle.acquisition,
        confirmed: cycle.confirmed,
        pos: cycle.pos,
        channels: state.controllers[cycle.controller].channels
      }
    end)
  end

  defp start_poll(state, targets) do
    ctx = %{
      recorder: self(),
      node_id: state.node_id,
      equipment_id: state.equipment_id,
      cycles: targets
    }

    task = Task.async(fn -> poll(ctx) end)
    %{state | fetch: %{kind: :poll, task: task, granted?: false}}
  end

  defp forget_positions(state) do
    controllers =
      Map.new(state.controllers, fn
        {name, %{open: %{} = open} = c} -> {name, %{c | open: %{open | pos: nil}}}
        other -> other
      end)

    %{state | controllers: controllers, pending: Enum.map(state.pending, &%{&1 | pos: nil})}
  end

  @doc false
  # Runs in the poll task: for each cycle, every channel from its next
  # index until it has caught up, storing each chunk. Returns per cycle
  # %{id, acquisition, seen, pos, done, new_acquisition}; `seen` is the id
  # a reply of this poll confirmed.
  def poll(ctx), do: Enum.map(ctx.cycles, &poll_cycle(ctx, &1))

  defp poll_cycle(ctx, target) do
    {acquisition, pos} =
      if target.pos, do: {target.acquisition, target.pos}, else: stored(target)

    result = %{
      id: target.id,
      acquisition: acquisition,
      seen: nil,
      pos: pos,
      done: MapSet.new(),
      new_acquisition: nil
    }

    if pos == nil,
      do: result,
      else: Enum.reduce_while(target.channels, result, &poll_role(ctx, target, &1, &2))
  end

  defp poll_role(ctx, target, channel, acc) do
    from = Map.get(acc.pos, channel.role, 0)

    confirmed? = target.confirmed or acc.seen != nil

    case poll_channel(ctx, target, channel, from, {acc.acquisition, confirmed?}, @late_replies) do
      {:ok, acquisition, pos, complete?} ->
        done = if complete?, do: MapSet.put(acc.done, channel.role), else: acc.done
        pos = Map.put(acc.pos, channel.role, pos)
        {:cont, %{acc | acquisition: acquisition, seen: acquisition, pos: pos, done: done}}

      {:error, acquisition, pos} ->
        {:cont, %{acc | acquisition: acquisition, pos: Map.put(acc.pos, channel.role, pos)}}

      # a reply was accepted before the error: the node confirmed the id
      {:partial, acquisition, pos} ->
        pos = Map.put(acc.pos, channel.role, pos)
        {:cont, %{acc | acquisition: acquisition, seen: acquisition, pos: pos}}

      {:new_acquisition, id} ->
        {:halt, %{acc | new_acquisition: id}}
    end
  end

  # The acquisition and the next index of each role from the stored chunks
  # (after a restart or a cancelled poll), {acquisition, nil} if they can't
  # be read. Chunks carry their acquisition, so a cycle whose row has no id
  # yet continues only with the acquisition its chunks came from.
  defp stored(target) do
    case safely(fn -> SecNodes.acquisition_chunks(target.id) end) do
      {:ok, chunks} ->
        acquisition =
          target.acquisition || chunks |> Enum.map(& &1.acquisition) |> Enum.min(fn -> nil end)

        pos =
          chunks
          |> Enum.filter(&(&1.acquisition == acquisition))
          |> Enum.group_by(& &1.role)
          |> Map.new(fn {role, cs} -> {role, Decode.joined_end(cs)} end)

        {acquisition, pos}

      {:error, error} ->
        Logger.warning(
          "Could not read the chunks of cycle #{target.id}: #{inspect(error, limit: 5)}"
        )

        {target.acquisition, nil}
    end
  end

  # The loop of nodebook's `_get_data_since` (rules 2–6): fetch again while a
  # reply was cut at `_max_chunk`, ignore a reply whose `start` is not the
  # one asked for or whose id is older (a late reply), and stop at another
  # acquisition. A cycle takes its first id only when the recorder agrees.
  # Until a reply confirms the cycle's id after recording became possible
  # again, any other id is another acquisition: a reply on the new
  # connection is not late, and a restarted node's ids may be lower.
  defp poll_channel(ctx, target, channel, pos, {acquisition, confirmed?} = known, late) do
    {reply, _bytes} = measure(ctx, channel, fn -> since(ctx, channel, pos) end)

    case judge(reply, pos, acquisition, confirmed?) do
      {:new_acquisition, _id} = new ->
        new

      :late when late > 0 ->
        poll_channel(ctx, target, channel, pos, known, late - 1)

      :late ->
        {:error, acquisition, pos}

      {:accept, r} when acquisition == nil ->
        if adopt?(ctx, target, r.acquisition),
          do: accept(ctx, target, channel, pos, r),
          else: {:error, nil, pos}

      {:accept, r} ->
        accept(ctx, target, channel, pos, r)

      {:error, reason} ->
        Logger.debug(
          "No chunk from #{channel.channel} for cycle #{target.id}: #{describe(reason)}"
        )

        {:error, acquisition, pos}
    end
  end

  # ids only grow while the node runs; 0 means it has no acquisition (it
  # restarted)
  defp judge({:error, reason}, _pos, _acquisition, _confirmed?), do: {:error, reason}

  defp judge({:ok, %{acquisition: id}}, _pos, _acquisition, _confirmed?) when id <= 0,
    do: {:new_acquisition, 0}

  defp judge({:ok, %{acquisition: id}}, _pos, acquisition, _confirmed?)
       when acquisition != nil and id > acquisition,
       do: {:new_acquisition, id}

  defp judge({:ok, %{acquisition: id}}, _pos, acquisition, true)
       when acquisition != nil and id < acquisition,
       do: :late

  defp judge({:ok, %{acquisition: id}}, _pos, acquisition, false)
       when acquisition != nil and id < acquisition,
       do: {:new_acquisition, id}

  defp judge({:ok, r}, pos, _acquisition, _confirmed?),
    do: if(r.start == min(pos, r.total), do: {:accept, r}, else: :late)

  # Asks the recorder whether the cycle may take `id` as its acquisition
  # (`may_adopt/3`).
  defp adopt?(ctx, target, id) do
    send(ctx.recorder, {:may_adopt, self(), target.id, id})

    receive do
      {:may_adopt, cycle_id, ^id, answer} when cycle_id == target.id -> answer
    after
      @adopt_timeout -> false
    end
  end

  # An empty final reply is stored too, so an acquisition without samples
  # gets its (empty) channel data. A reply without samples while more are
  # waiting would loop: it ends this poll.
  defp accept(ctx, target, channel, pos, r) do
    n = List.last(r.data.len)
    next = r.start + n
    store? = n > 0 or (r.complete and r.total == 0)

    cond do
      store? and store_chunk(target.id, channel, r) != :ok ->
        {:partial, r.acquisition, pos}

      # cut at `_max_chunk`: more is waiting
      next < r.total and n > 0 ->
        case poll_channel(ctx, target, channel, next, {r.acquisition, true}, @late_replies) do
          {:error, acquisition, pos} -> {:partial, acquisition, pos}
          other -> other
        end

      next < r.total ->
        {:partial, r.acquisition, next}

      true ->
        {:ok, r.acquisition, next, r.complete}
    end
  end

  defp since(ctx, channel, pos) do
    case since_data().(ctx.node_id, channel.channel, pos) do
      {:done, _module, _command, [value | _]} -> since_reply(channel, Decode.string_keys(value))
      {:error, :timeout} -> {{:error, :timeout}, 0, :timeout}
      other -> {{:error, other}, 0, :error}
    end
  end

  defp since_reply(
         channel,
         %{
           "acquisition" => id,
           "start" => start,
           "total" => total,
           "complete" => complete,
           "data" => data
         }
       )
       when is_number(id) and is_integer(start) and is_integer(total) and is_boolean(complete) do
    case Decode.normalise(:matrix, channel.since, data) do
      {:ok, stored} ->
        reply = %{acquisition: id, start: start, total: total, complete: complete, data: stored}
        {{:ok, reply}, byte_size(stored.data), :ok}

      {:error, reason} ->
        {{:error, {:unusable, reason}}, 0, :error}
    end
  end

  defp since_reply(_channel, value),
    do: {{:error, {:unusable, "unexpected reply #{inspect(value, limit: 5)}"}}, 0, :error}

  defp store_chunk(cycle_id, channel, reply) do
    chunk = %{
      cycle_id: cycle_id,
      role: channel.role,
      acquisition: reply.acquisition,
      start: reply.start,
      count: List.last(reply.data.len),
      elementtype: reply.data.elementtype,
      len: reply.data.len,
      data: reply.data.data
    }

    case safely(fn -> SecNodes.store_acquisition_chunk(chunk) end) do
      {:ok, _} ->
        :ok

      {:error, error} ->
        Logger.warning(
          "Could not store a chunk of cycle #{cycle_id}: #{inspect(error, limit: 5)}"
        )

        :error
    end
  end

  defp since_data do
    Application.get_env(:secant_service, :acquisition_get_data_since, fn node_id,
                                                                         channel,
                                                                         start ->
      SecantClient.NodeStatem.execute_command(
        node_id,
        channel,
        "_get_data_since",
        Integer.to_string(start)
      )
    end)
  end

  # A poll's outcome for one cycle (gone meanwhile: ignored). A cycle whose
  # roles all have every sample is finalised; an open one first ends at
  # the current status, unless that is still BUSY (prepare during a run
  # ends the acquisition without IDLE). Another acquisition id ends the
  # cycle with what it has; an open one's controller gets a cycle for the
  # new acquisition. An ended cycle still missing samples is finalised
  # without them after #{@poll_tries} polls.
  defp progress(result, state) do
    case locate(state, result.id) do
      nil ->
        state

      {where, cycle} ->
        module = cycle.controller
        roles = Enum.map(state.controllers[module].channels, & &1.role)
        pos = result.pos || cycle.pos

        sample_count =
          if pos != nil and roles != [] and Enum.all?(roles, &Map.has_key?(pos, &1)),
            do: roles |> Enum.map(&pos[&1]) |> Enum.min(),
            else: cycle.sample_count

        # a channel that gave its last sample stays done (rule 4)
        updated = %{
          cycle
          | acquisition: result.acquisition || cycle.acquisition,
            confirmed: cycle.confirmed or result.seen != nil,
            pos: pos,
            done: MapSet.union(cycle.done, result.done),
            sample_count: sample_count
        }

        state =
          state
          |> put_cycle(where, updated)
          |> note_acquisition(module, result.seen)

        state =
          if {updated.acquisition, updated.sample_count} !=
               {cycle.acquisition, cycle.sample_count},
             do: enqueue(state, row(state, updated, where)),
             else: state

        next(state, where, updated, all_done?(state, updated), result.new_acquisition)
    end
  end

  # id 0 for a running cycle without an id: a late reply (nodebook gives a
  # BUSY controller an id), the cycle waits for its own
  defp next(state, :open, %{acquisition: nil} = cycle, _all_done?, id)
       when is_number(id) and id <= 0 do
    state = put_in(state.controllers[cycle.controller].acquisition, nil)

    if running?(state, cycle),
      do: state,
      else: ended_by_new_acquisition(state, :open, cycle, id)
  end

  defp next(state, where, cycle, _all_done?, id) when id != nil,
    do: ended_by_new_acquisition(state, where, cycle, id)

  defp next(state, :pending, cycle, true, nil),
    do: update_pending(state, cycle.id, &%{&1 | finalise: true})

  defp next(state, :pending, cycle, false, nil) do
    update_pending(state, cycle.id, fn c ->
      tries = c.tries + 1
      %{c | tries: tries, finalise: c.finalise or tries >= @poll_tries}
    end)
  end

  defp next(state, :open, cycle, true, nil) do
    if running?(state, cycle),
      do: state,
      else: state |> end_at_status(cycle) |> update_pending(cycle.id, &%{&1 | finalise: true})
  end

  # the node sets `complete` on every channel at once: one channel done means
  # the acquisition ended, and the missing samples get the polls of an ended
  # cycle (a channel that keeps failing would keep it open)
  defp next(state, :open, cycle, false, nil) do
    if MapSet.size(cycle.done) == 0 or running?(state, cycle),
      do: state,
      else: end_at_status(state, cycle)
  end

  defp ended_by_new_acquisition(state, where, cycle, id) do
    module = cycle.controller
    # 0: the node restarted and has no acquisition
    at =
      if id > 0,
        do: from_seconds(id),
        else: state.controllers[module].status_at || DateTime.utc_now()

    # a node restarted with its clock set back gives an id before the cycle
    ended = not_before(at, cycle.started_at)

    state =
      case where do
        # the node restarted: the next BUSY opens a cycle even without
        # another status between
        :open when id <= 0 ->
          state
          |> close(module, nil, nil, ended, [])
          |> put_in([:controllers, module, :status], nil)

        :open ->
          close(state, module, nil, nil, ended, [])

        # the new acquisition started before the status ended this one
        :pending when is_number(cycle.acquisition) and id > cycle.acquisition ->
          if cycle.ended_at != nil and DateTime.compare(ended, cycle.ended_at) == :lt,
            do: end_earlier(state, cycle, ended),
            else: state

        :pending ->
          state
      end

    # an id below the cycle's: the node restarted, its ids seen before
    # don't refuse the ones to come
    state =
      if id <= 0 or (cycle.acquisition != nil and id < cycle.acquisition),
        do: put_in(state.controllers[module].acquisition, nil),
        else: state

    # an ended cycle that is still its controller's latest: the new
    # acquisition has no cycle yet (a short one after `prepare`, ended
    # before a poll saw its id)
    newest = state.controllers[module].acquisition

    latest? =
      where == :open or
        (not cycle.finalise and (newest == nil or id > newest) and latest_cycle?(state, cycle))

    # a cycle that had every sample lost nothing
    lost? = not all_done?(state, cycle)
    state = update_pending(state, cycle.id, &%{&1 | finalise: true, lost: lost?})

    if lost?,
      do:
        Logger.warning(
          "Acquisition cycle #{cycle.id} of #{module} lost its end: the node has another acquisition"
        )

    if id > 0 and latest?,
      do:
        state
        |> open(module, at, %{acquisition: id, confirmed: true})
        |> note_acquisition(module, id)
        |> Map.put(:poll_due?, true),
      else: state
  end

  defp not_before(at, nil), do: at
  defp not_before(at, start), do: Enum.max([at, start], DateTime)

  # an unknown status (not read yet, or forgotten at a reconnect) waits
  defp running?(state, cycle) do
    code = state.controllers[cycle.controller].status
    code == nil or (busy?(code) and not preparing?(code))
  end

  # at the controller's current status; one older than the cycle (it ended
  # the cycle before) gives the cycle's start as its end
  defp end_at_status(state, cycle) do
    module = cycle.controller
    %{status: code, status_text: text, status_at: at} = state.controllers[module]
    close(state, module, code, text, not_before(at || DateTime.utc_now(), cycle.started_at), [])
  end

  defp end_earlier(state, cycle, at) do
    updated = %{cycle | ended_at: at, end_status_code: nil, end_status_text: nil}
    state |> put_cycle(:pending, updated) |> enqueue(row(state, updated, :pending))
  end

  # no open cycle of its controller, and no other cycle of it started later
  defp latest_cycle?(state, cycle) do
    state.controllers[cycle.controller].open == nil and
      not Enum.any?(
        state.pending,
        &(&1.controller == cycle.controller and &1.id != cycle.id and
            DateTime.compare(&1.started_at, cycle.started_at) != :lt)
      )
  end

  defp all_done?(state, cycle) do
    roles = Enum.map(state.controllers[cycle.controller].channels, & &1.role)
    Enum.all?(roles, &MapSet.member?(cycle.done, &1))
  end

  # The poll task asks whether a cycle without an id may take `id`: not when
  # it is gone or to be finalised (a new cycle replaced it), when the id is
  # not newer than the controller's newest or another of its cycles has it,
  # or when it started after the cycle ended. A yes records the id at once.
  # A cycle and an id that started after it (nodebook assigns the id at
  # `go`, before BUSY): its BUSY was missed while the cycle stayed open, so
  # the cycle ends there and one opens for the id (an ended cycle only if it
  # is still its controller's latest).
  defp may_adopt(state, cycle_id, id) do
    case locate(state, cycle_id) do
      {_where, %{acquisition: ^id}} ->
        {true, state}

      {where, %{acquisition: nil, finalise: false} = cycle} ->
        newest = state.controllers[cycle.controller].acquisition

        cond do
          id <= 0 or
            (cycle.ended_at != nil and DateTime.compare(from_seconds(id), cycle.ended_at) == :gt) or
              known?(state, cycle.controller, id) ->
            {false, state}

          newest != nil and id <= newest ->
            # a node's ids only grow while it runs; log it, as nothing is recorded
            Logger.warning(
              "Acquisition cycle #{cycle_id} of #{cycle.controller} refused the node's " <>
                "acquisition #{id}: not newer than #{newest}"
            )

            {false, state}

          cycle.started_at != nil and
              DateTime.compare(from_seconds(id), cycle.started_at) == :gt ->
            {false, replace(state, where, cycle, id)}

          true ->
            updated = %{cycle | acquisition: id, confirmed: true}

            state =
              state
              |> put_cycle(where, updated)
              |> note_acquisition(cycle.controller, id)
              |> enqueue(row(state, updated, where))

            {true, state}
        end

      _ ->
        {false, state}
    end
  end

  defp known?(state, module, id) do
    open = state.controllers[module].open

    (open != nil and open.acquisition == id) or
      Enum.any?(state.pending, &(&1.controller == module and &1.acquisition == id))
  end

  defp replace(state, :pending, cycle, id) do
    if latest_cycle?(state, cycle),
      do: state |> end_earlier(cycle, from_seconds(id)) |> start_replacing(cycle, id),
      else: state
  end

  defp replace(state, :open, cycle, id) do
    state
    |> close(cycle.controller, nil, nil, from_seconds(id), [])
    |> start_replacing(cycle, id)
  end

  defp start_replacing(state, cycle, id) do
    module = cycle.controller
    at = from_seconds(id)

    state
    |> update_pending(cycle.id, &%{&1 | finalise: true, lost: true})
    |> open(module, at, %{acquisition: id, confirmed: true})
    |> note_acquisition(module, id)
    |> Map.put(:poll_due?, true)
  end

  defp locate(state, id) do
    case Enum.find(state.controllers, fn {_m, c} -> match?(%{id: ^id}, c.open) end) do
      {_module, c} ->
        {:open, c.open}

      nil ->
        case Enum.find(state.pending, &(&1.id == id)) do
          nil -> nil
          cycle -> {:pending, cycle}
        end
    end
  end

  defp put_cycle(state, :open, cycle), do: put_in(state.controllers[cycle.controller].open, cycle)
  defp put_cycle(state, :pending, cycle), do: update_pending(state, cycle.id, fn _ -> cycle end)

  defp update_pending(state, id, fun),
    do: %{state | pending: Enum.map(state.pending, &if(&1.id == id, do: fun.(&1), else: &1))}

  # the status is forgotten too: the client reports the node active before
  # `activate` resends the statuses, so one from before would be acted on
  defp unconfirm(%{open: %{} = open} = c),
    do: %{forget_status(c) | open: %{open | confirmed: false}}

  defp unconfirm(c), do: forget_status(c)

  defp forget_status(c),
    do: %{c | acquisition: nil, status: nil, status_text: nil, status_at: nil}

  defp note_acquisition(state, _module, nil), do: state

  defp note_acquisition(state, module, id) do
    update_in(state.controllers[module].acquisition, fn
      nil -> id
      last -> max(last, id)
    end)
  end

  defp start_finalise(state, cycle) do
    ctx = %{
      cycle: cycle,
      channels: state.controllers[cycle.controller].channels,
      row: row(state, cycle, :done)
    }

    task = Task.async(fn -> finalise_cycle(ctx) end)
    %{state | fetch: %{kind: :finalise, task: task, cycle: cycle, granted?: true}}
  end

  @doc false
  # Runs in the finalise task: joins each channel's chunks into its channel
  # data, one channel at a time, all cut at the shortest channel (rule 5),
  # writes the done cycle row, and then deletes the chunks, once every
  # channel that had chunks is stored.
  def finalise_cycle(ctx) do
    deadline = System.monotonic_time(:millisecond) + @store_budget
    id = ctx.cycle.id

    case retrying(
           fn -> SecNodes.acquisition_chunks(id) end,
           deadline,
           "read the chunks of cycle #{id}"
         ) do
      {:ok, chunks} ->
        acquisition =
          ctx.cycle.acquisition || chunks |> Enum.map(& &1.acquisition) |> Enum.min(fn -> nil end)

        by_role =
          chunks |> Enum.filter(&(&1.acquisition == acquisition)) |> Enum.group_by(& &1.role)

        cut =
          by_role
          |> Enum.map(fn {_role, cs} -> Decode.joined_end(cs) end)
          |> Enum.min(fn -> 0 end)

        lens = for {_role, [first | _]} <- by_role, do: Enum.drop(first.len, -1) ++ [cut]
        stride = common_stride(lens)

        stored =
          for channel <- ctx.channels,
              Map.has_key?(by_role, channel.role),
              data = join_channel(id, channel, acquisition, cut, deadline),
              data != nil,
              row = channel_row(id, channel, data, stride),
              :ok == store_row(row, deadline),
              do: {channel, row}

        whole? =
          not ctx.cycle.lost and Enum.all?(ctx.channels, &MapSet.member?(ctx.cycle.done, &1.role))

        summary = ctx |> summary(stored, whole?) |> Map.put(:acquisition, acquisition)

        done = fn -> SecNodes.record_acquisition_cycle(Map.merge(ctx.row, summary)) end

        if length(stored) == map_size(by_role) and
             match?({:ok, _}, retrying(done, deadline, "finish cycle #{id}")),
           do: delete_chunks(id, deadline)

        {:stored, summary}

      :error ->
        {:stored, %{complete: false, sample_count: nil}}
    end
  end

  defp join_channel(cycle_id, channel, acquisition, cut, deadline) do
    read = fn ->
      SecNodes.acquisition_chunks(cycle_id,
        query: [filter: [role: channel.role, acquisition: acquisition]],
        load: [:data]
      )
    end

    case retrying(read, deadline, "read #{channel.role} of cycle #{cycle_id}") do
      {:ok, chunks} -> chunks |> Decode.join() |> Decode.take(cut)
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

    retrying(delete, deadline, "delete the chunks of cycle #{cycle_id}")
  end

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
  defp drain(state, deadline) do
    rows =
      case state.in_flight do
        %{task: task, row: row} ->
          case Task.yield(task, remaining(deadline)) || Task.shutdown(task, :brutal_kill) do
            {:ok, {:ok, _}} -> done_writing(state, row).writes
            _ -> state.writes
          end

        nil ->
          state.writes
      end

    Enum.each(rows, fn row ->
      task = Task.async(fn -> safely(fn -> SecNodes.record_acquisition_cycle(row) end) end)
      Task.yield(task, remaining(deadline)) || Task.shutdown(task, :brutal_kill)
    end)

    %{state | writes: [], in_flight: nil}
  end
end
