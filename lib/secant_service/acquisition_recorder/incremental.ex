defmodule SecantService.AcquisitionRecorder.Incremental do
  @write_retry 5_000
  @stop_budget 5_000
  # how often channels with `_get_data_since` are fetched while a cycle runs
  @poll_interval 2_000
  # polls of an ended cycle before it is handed to Finaliser without missing data
  @poll_tries 3
  # late replies ignored per `_get_data_since` request
  @late_replies 3

  @moduledoc """
  ID-driven incremental recorder for a single `AcquisitionController` whose
  channels all support nodebook's `_get_data_since(start)`.

  One process per incremental controller, supervised by
  `SecantService.AcquisitionRecorder`.

  ## State machine

  Instead of opening empty cycles on `BUSY` and reconciling status with
  acquisition IDs later, the node's positive `acquisition` ID defines every
  cycle:

    * **Idle (`active: nil`)**: polls on status changes and while the
      controller's status is `BUSY`, `PREPARED`, or unknown (`nil`). When a
      reply brings a positive `acquisition` ID not yet recorded in this
      session (checked against `last_acq` in the current connection epoch, and
      against Postgres on a fresh epoch), the poll task creates the `:open`
      cycle row (`started_at = from_seconds(id)`), notifies this process, and
      stores chunks as they arrive.
    * **Recording (`active: %{...}`)**: tracks one active `acquisition` ID
      (either `:open` while running or `:pending` during up to #{@poll_tries}
      tail polls after the acquisition ends). It holds the cycle meanwhile
      (`SecantService.AcquisitionRecorder.Finaliser.claim/1`).

  Controller `status` updates are hints and end-metadata only: entering
  `BUSY`/`PREPARING` or leaving `BUSY` triggers an immediate poll, and
  leaving `BUSY`/`PREPARED` attaches `(ended_at, end_status_code,
  end_status_text)`. When recording becomes possible again after a reconnect,
  `last_acq` is cleared and any active cycle becomes unconfirmed
  (`confirmed?: false`) so a node restarted with its clock set back is
  recognised cleanly. The status is cleared when the connection is lost; one
  received since the new connection was initialised is kept.

  An acquisition may have run while the node was not recorded, or began just
  before. So when recording becomes possible in a session that was recorded
  before (`SecantService.RecordingTracker.recorded_before?/1`), or the finaliser
  had to release a cycle first, the node is asked whatever its status, up to
  #{@poll_tries} times until it answers.

  ## Finalisation handoff

  Once an acquisition finishes (all channels `complete`, another acquisition
  ID or ID `0` arrives, a new `BUSY` supersedes a `:pending` cycle, or
  #{@poll_tries} tail polls fail), this process writes the `:pending` row
  with `complete: whole?`, releases the cycle and hands it to
  `SecantService.AcquisitionRecorder.Finaliser`, and immediately returns to
  idle (or starts polling the new acquisition) without waiting for Postgres
  chunk joining. A cycle that waited for that when the service stopped is handed
  over at the start, and stays complete if it was. If the finaliser is at work on
  the cycle to go on with, recording starts once it has released it.
  """
  use GenServer
  require Logger

  alias SecantService.Acquisition
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.Common
  alias SecantService.AcquisitionRecorder.Finaliser
  alias SecantService.ClientNode
  alias SecantService.DBErrors
  alias SecantService.RecordingTracker
  alias SecantService.SecNodes
  alias SecantService.Topics

  @client_pubsub :secant_client_pubsub

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)

  def child_spec({node_db, controller, channels}) do
    %{
      id: {__MODULE__, controller},
      start: {__MODULE__, :start_link, [{node_db, controller, channels}]},
      shutdown: @stop_budget + 3_000
    }
  end

  def child_spec(node_db) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [node_db]},
      shutdown: @stop_budget + 3_000
    }
  end

  # -- init ----------------------------------------------------------------------

  @impl true
  def init({node_db, controller, channels}) when is_binary(controller) and channels != [] do
    init_controller(node_db, controller, channels)
  end

  def init(%{modules: modules} = node_db) when is_list(modules) do
    case Enum.find(Acquisition.recordable_controllers(modules), fn {_mod, chs} ->
           Acquisition.incremental?(chs)
         end) do
      {module, channels} -> init_controller(node_db, module.name, channels)
      nil -> :ignore
    end
  end

  def init(_arg), do: :ignore

  defp init_controller(node_db, controller, channels) do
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
      controller: controller,
      channels: channels,
      status: nil,
      status_text: nil,
      status_at: nil,
      # highest confirmed acquisition id in the current connection epoch
      last_acq: nil,
      # nil when :idle, or %{id, acquisition, ...} when recording
      active: nil,
      # retries when BUSY -> IDLE happened while :idle and the first poll
      # failed, or when an acquisition may have run while not recording
      idle_tries: 0,
      node: nil,
      monitor: nil,
      started?: false,
      statuses_missed?: false,
      # whether the session was recorded before recording is possible (again)
      recorded?: false,
      settle_retry: nil,
      poll: nil,
      poll_due?: false,
      writes: [],
      in_flight: nil,
      retry_pending?: false
    }

    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state) do
    schedule_poll()

    {:noreply, state |> Common.snapshot(&put_node/2) |> settle() |> run()}
  end

  # -- messages ------------------------------------------------------------------

  @impl true
  def handle_info(
        {:value_update, controller, "status", [value | rest]},
        %{controller: controller} = state
      ) do
    qualifiers = List.first(rest) || %{}

    state =
      case value do
        [code, text | _] when is_integer(code) ->
          status(state, code, text, Common.at(qualifiers))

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

  def handle_info(:settle, state), do: {:noreply, state |> settle() |> run()}

  # One-way notification from an idle poll task right after it inserts the new
  # :open row in Postgres, so a disconnect mid-poll still preserves `active`.
  def handle_info(
        {:cycle_opened, pid, cycle_id, acq_id},
        %{poll: %{pid: pid}, active: nil} = state
      ) do
    Finaliser.claim(cycle_id)

    active = new_active(cycle_id, acq_id)
    state = %{state | active: active, last_acq: max_acq(state.last_acq, acq_id), idle_tries: 0}
    {:noreply, state}
  end

  def handle_info({:cycle_opened, _pid, _cycle_id, _acq_id}, state), do: {:noreply, state}

  def handle_info(:poll, state) do
    schedule_poll()

    state =
      if should_poll_on_tick?(state),
        do: %{state | poll_due?: true},
        else: state

    {:noreply, run(state)}
  end

  def handle_info({ref, result}, %{poll: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> polled(result) |> run()}
  end

  def handle_info({ref, result}, %{in_flight: %{task: %{ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> written(result) |> run()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{poll: %{ref: ref}} = state) do
    Logger.error(
      "Polling acquisition data of #{state.uuid}/#{state.controller} crashed: #{inspect(reason)}"
    )

    {:noreply, state |> polled(:crashed) |> run()}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, reason},
        %{in_flight: %{task: %{ref: ref}}} = state
      ) do
    Logger.warning("Writing an acquisition cycle crashed: #{inspect(reason)}")
    {:noreply, %{state | in_flight: nil} |> run()}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{monitor: ref} = state) do
    node = state.node && %{state.node | state: :disconnected}
    {:noreply, %{state | monitor: nil} |> put_node(node) |> run()}
  end

  def handle_info(:retry_write, state), do: {:noreply, %{state | retry_pending?: false} |> run()}

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    if state.poll, do: Task.shutdown(state.poll, :brutal_kill)
    deadline = System.monotonic_time(:millisecond) + @stop_budget
    drain(state, deadline)
    :ok
  end

  # -- the node ------------------------------------------------------------------

  defp put_node(state, node) do
    was = state
    was? = Common.possible?(was)
    state = %{state | node: node}
    now? = Common.possible?(state)
    state = if Common.forget_statuses?(was, state), do: forget_status(state), else: state

    cond do
      # the node may have restarted with its clock set back
      now? and not was? ->
        active = state.active && %{state.active | confirmed?: false}

        %{state | last_acq: nil, active: active}
        |> read_missed_status()
        |> ask_for_missed()

      was? and not now? ->
        state = cancel_poll(state)
        active = state.active && %{state.active | pos: nil}
        %{state | active: active, poll_due?: false, recorded?: true}

      true ->
        state
    end
  end

  defp forget_status(state),
    do: %{state | status: nil, status_text: nil, status_at: nil, statuses_missed?: false}

  defp read_missed_status(%{statuses_missed?: true, status: nil} = state) do
    state = %{state | statuses_missed?: false}

    case Common.current_statuses(state, [state.controller]) do
      statuses when map_size(statuses) == 0 ->
        state

      statuses ->
        Enum.reduce(statuses, state, fn {_, {c, text, at}}, s -> status(s, c, text, at) end)
    end
  end

  defp read_missed_status(state), do: %{state | statuses_missed?: false}

  # An acquisition may have run since the session was last recorded. One that is
  # stored already is recognised by its id.
  defp ask_for_missed(%{started?: true, recorded?: true, active: nil} = state) do
    if Common.possible?(state),
      do: %{state | poll_due?: true, idle_tries: @poll_tries},
      else: state
  end

  defp ask_for_missed(state), do: state

  defp cancel_poll(%{poll: nil} = state), do: state

  defp cancel_poll(%{poll: task} = state) do
    Task.shutdown(task, :brutal_kill)
    %{state | poll: nil}
  end

  # -- settling at start ---------------------------------------------------------

  defp settle(state) do
    with {:ok, records} <- read_unfinished(state.uuid, state.controller),
         {:ok, recorded?} <- recorded_before(state),
         {:ok, records} <- claim_latest(state, records) do
      settled(%{state | recorded?: recorded?}, records)
    else
      :finalising ->
        # It has a cycle, so the session was recorded: an acquisition that comes
        # and goes meanwhile is missed, and asked for then
        Process.send_after(self(), :settle, Common.next_settle_retry(nil))
        %{state | recorded?: true}

      {:error, error} ->
        if Common.retry_read?(error) do
          delay = Common.next_settle_retry(state.settle_retry)

          Logger.warning(
            "Could not read the acquisition cycles of #{state.uuid}/#{state.controller}, " <>
              "trying again in #{delay} ms: " <> inspect(error, limit: 5)
          )

          Process.send_after(self(), :settle, delay)
          %{state | settle_retry: delay}
        else
          Logger.error(
            "Could not read the acquisition cycles of #{state.uuid}/#{state.controller}, " <>
              "recording them without: " <> inspect(error, limit: 5)
          )

          settled(state, [])
        end
    end
  end

  # The finaliser may have finished the cycle after `records` were read, so they
  # are read again.
  defp claim_latest(_state, []), do: {:ok, []}

  defp claim_latest(state, records) do
    %{id: id} = Common.latest_record(records)

    if Finaliser.claim(id) do
      with {:ok, [_ | _] = records} <- read_unfinished(state.uuid, state.controller),
           %{id: ^id} <- Common.latest_record(records) do
        {:ok, records}
      else
        {:error, error} ->
          Finaliser.release(id)
          {:error, error}

        _another_or_none ->
          Finaliser.release(id)
          :finalising
      end
    else
      :finalising
    end
  end

  defp recorded_before(%{recorded?: true}), do: {:ok, true}

  defp recorded_before(state),
    do: Common.safely(fn -> RecordingTracker.recorded_before?(state.uuid) end)

  defp read_unfinished(uuid, controller) do
    case Application.get_env(:secant_service, :acquisition_read_unfinished) do
      nil ->
        SecNodes.unfinished_controller_cycles(uuid, controller)

      fun ->
        case fun.(uuid) do
          {:ok, records} -> {:ok, Enum.filter(records, &(&1.controller == controller))}
          other -> other
        end
    end
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  defp settled(state, records) do
    controller = state.controller

    state =
      case Common.known_statuses(state, [controller]) do
        %{^controller => {code, text, at}} ->
          %{state | status: code, status_text: text, status_at: at}

        _ ->
          state
      end

    state = %{
      state
      | started?: true,
        settle_retry: nil,
        statuses_missed?: Common.statuses_missed?(state)
    }

    state =
      case records do
        [] ->
          poll_if_busy(state)

        _ ->
          latest = Common.latest_record(records)

          for old <- records, old.id != latest.id do
            Finaliser.enqueue(old.id, channels: state.channels)
          end

          adopt_latest(state, latest)
      end

    # the one it goes on with is claimed by now
    Common.register_ready(state.uuid, [controller])
    ask_for_missed(state)
  end

  defp poll_if_busy(state),
    do: if(Common.busy?(state.status), do: %{state | poll_due?: true}, else: state)

  # it has every sample and only waits to be joined
  defp adopt_latest(state, %{state: :pending, complete: true} = record) do
    hand_over(record.id, state.channels)
    poll_if_busy(state)
  end

  defp adopt_latest(state, record) do
    case record.acquisition || chunks_acquisition(record.id) do
      nil ->
        # Leftover row without an acquisition ID or chunks: finalise as empty incomplete
        hand_over(record.id, state.channels)
        state

      acq ->
        adopt_with_acquisition(state, record, acq)
    end
  end

  defp adopt_with_acquisition(state, record, acq) do
    active = active_from_record(record, acq)
    code = state.status

    cond do
      record.state == :open and status_ended?(code) ->
        ended = Common.not_before(state.status_at || DateTime.utc_now(), active.started_at)

        pending = %{
          active
          | state: :pending,
            ended_at: ended,
            end_status_code: code,
            end_status_text: state.status_text
        }

        %{state | active: pending, poll_due?: true}
        |> enqueue(row(state, pending, :pending), false)

      record.state == :pending and plain_busy?(code) ->
        state |> handoff(active, false) |> Map.put(:poll_due?, true)

      true ->
        %{state | active: active}
    end
  end

  defp active_from_record(record, acq) do
    %{
      id: record.id,
      acquisition: acq,
      started_at: record.started_at,
      ended_at: record.ended_at,
      end_status_code: record.end_status_code,
      end_status_text: record.end_status_text,
      state: record.state,
      pos: nil,
      done: MapSet.new(),
      confirmed?: false,
      tries: 0,
      sample_count: record.sample_count,
      superseded?: false
    }
  end

  defp status_ended?(code),
    do: code != nil and not Common.busy?(code) and not Common.prepared?(code)

  defp plain_busy?(code), do: Common.busy?(code) and not Common.preparing?(code)

  defp chunks_acquisition(cycle_id) do
    case Common.safely(fn -> SecNodes.acquisition_chunks(cycle_id) end) do
      {:ok, chunks} -> chunks |> Enum.map(& &1.acquisition) |> Enum.min(fn -> nil end)
      _ -> nil
    end
  end

  # -- status updates ------------------------------------------------------------

  defp status(%{started?: false} = state, _code, _text, _at), do: state

  defp status(state, code, text, at) do
    # of the session that follows this one
    if Common.other_session?(state), do: state, else: put_status(state, code, text, at)
  end

  defp put_status(state, code, text, at) do
    prev = state.status

    if prev == code do
      %{state | status_text: text, status_at: at}
    else
      state = %{state | status: code, status_text: text, status_at: at}
      on_status_change(state, prev, code, text, at)
    end
  end

  defp on_status_change(%{active: nil} = state, prev, code, _text, _at) do
    cond do
      Common.busy?(code) or Common.prepared?(code) ->
        %{state | poll_due?: true, idle_tries: 0}

      prev != nil and (Common.busy?(prev) or Common.prepared?(prev)) ->
        # A short run may have ended before the first poll; retry up to @poll_tries
        %{state | poll_due?: true, idle_tries: @poll_tries}

      true ->
        state
    end
  end

  defp on_status_change(%{active: %{state: :open} = active} = state, _prev, code, text, at) do
    cond do
      not Common.busy?(code) and not Common.prepared?(code) ->
        ended = Common.not_before(at, active.started_at)

        pending = %{
          active
          | state: :pending,
            ended_at: ended,
            end_status_code: code,
            end_status_text: text
        }

        if all_done?(state, pending) do
          handoff(state, pending, true)
        else
          %{state | active: pending, poll_due?: true}
          |> enqueue(row(state, pending, :pending), false)
        end

      Common.preparing?(code) ->
        if all_done?(state, active) do
          end_at_status_and_handoff(state, active, true)
        else
          %{state | poll_due?: true}
        end

      Common.prepared?(code) and all_done?(state, active) ->
        end_at_status_and_handoff(state, active, true)

      true ->
        state
    end
  end

  defp on_status_change(%{active: %{state: :pending} = active} = state, _prev, code, _text, _at) do
    if Common.busy?(code) and not Common.preparing?(code) do
      if state.poll == nil do
        state
        |> handoff(active, all_done?(state, active))
        |> Map.put(:poll_due?, true)
      else
        %{state | active: %{active | superseded?: true}}
      end
    else
      state
    end
  end

  # -- polling -------------------------------------------------------------------

  defp run(state), do: state |> maybe_poll() |> flush()

  defp schedule_poll do
    Process.send_after(
      self(),
      :poll,
      Application.get_env(:secant_service, :acquisition_poll_interval, @poll_interval)
    )
  end

  defp should_poll_on_tick?(%{started?: false}), do: false
  defp should_poll_on_tick?(%{active: %{}}), do: true
  defp should_poll_on_tick?(%{idle_tries: n}) when n > 0, do: true

  defp should_poll_on_tick?(%{status: code}) do
    code == nil or Common.busy?(code) or Common.prepared?(code)
  end

  defp maybe_poll(%{started?: true, poll_due?: true, poll: nil} = state) do
    cond do
      not Common.possible?(state) ->
        %{state | poll_due?: false}

      # Wait for any handoff :pending write to commit before opening a new :open
      # cycle (preserves the one_open_per_controller unique index and guarantees
      # Finaliser reads the committed :pending metadata).
      handoff_in_flight?(state) ->
        state

      true ->
        start_poll(%{state | poll_due?: false})
    end
  end

  defp maybe_poll(state), do: state

  defp handoff_in_flight?(state) do
    match?(%{handoff: true}, state.in_flight) or Enum.any?(state.writes, & &1.handoff)
  end

  defp start_poll(state) do
    ctx = %{
      recorder: self(),
      node_id: state.node_id,
      uuid: state.uuid,
      equipment_id: state.equipment_id,
      controller: state.controller,
      channels: state.channels,
      last_acq: state.last_acq
    }

    task =
      case state.active do
        nil ->
          Task.async(fn -> {:idle, poll_idle(ctx)} end)

        active ->
          target = %{
            id: active.id,
            acquisition: active.acquisition,
            confirmed?: active.confirmed?,
            pos: active.pos
          }

          Task.async(fn -> {:active, poll_active(ctx, target)} end)
      end

    %{state | poll: task}
  end

  # -- poll task (runs inside Task.async) ----------------------------------------

  @doc false
  def poll_active(ctx, target) do
    pos = target.pos || stored_pos(target.id, target.acquisition)

    acc = %{
      id: target.id,
      acquisition: target.acquisition,
      seen: nil,
      pos: pos,
      done: MapSet.new(),
      new_acquisition: nil
    }

    if pos == nil do
      acc
    else
      Enum.reduce_while(ctx.channels, acc, &poll_role(ctx, target.id, target.confirmed?, &1, &2))
    end
  end

  @doc false
  def poll_idle(ctx) do
    acc = %{
      cycle_id: nil,
      acquisition: nil,
      seen: nil,
      pos: %{},
      done: MapSet.new(),
      saw_zero?: false,
      saw_known: nil,
      new_acquisition: nil
    }

    Enum.reduce_while(ctx.channels, acc, fn channel, acc ->
      if acc.cycle_id == nil do
        poll_idle_role(ctx, channel, acc)
      else
        poll_role(ctx, acc.cycle_id, true, channel, acc)
      end
    end)
  end

  defp poll_idle_role(ctx, channel, acc) do
    case poll_idle_channel(ctx, channel, ctx.last_acq, @late_replies) do
      {:open, cycle_id, acq_id, pos, complete?} ->
        done = if complete?, do: MapSet.put(acc.done, channel.role), else: acc.done

        {:cont,
         %{
           acc
           | cycle_id: cycle_id,
             acquisition: acq_id,
             seen: acq_id,
             pos: Map.put(acc.pos, channel.role, pos),
             done: done
         }}

      {:open_partial, cycle_id, acq_id, pos} ->
        {:cont,
         %{
           acc
           | cycle_id: cycle_id,
             acquisition: acq_id,
             seen: acq_id,
             pos: Map.put(acc.pos, channel.role, pos)
         }}

      {:open_new_acq, cycle_id, acq_id, new_id} ->
        {:halt,
         %{
           acc
           | cycle_id: cycle_id,
             acquisition: acq_id,
             seen: acq_id,
             new_acquisition: new_id
         }}

      :zero ->
        {:halt, %{acc | saw_zero?: true}}

      {:known, id} ->
        {:halt, %{acc | saw_known: id}}

      :error ->
        {:cont, acc}
    end
  end

  defp poll_idle_channel(ctx, channel, last_acq, late) do
    {reply, _bytes} = Common.measure(ctx.equipment_id, channel, fn -> since(ctx, channel, 0) end)

    case judge_idle(reply, last_acq) do
      :zero ->
        :zero

      {:known, id} ->
        {:known, id}

      :late when late > 0 ->
        poll_idle_channel(ctx, channel, last_acq, late - 1)

      :late ->
        :error

      {:candidate, r} ->
        open_and_accept(ctx, channel, r)

      {:error, reason} ->
        Logger.debug(
          "No chunk from #{channel.channel} while idle on #{ctx.controller}: #{Common.describe(reason)}"
        )

        :error
    end
  end

  defp judge_idle({:error, reason}, _last_acq), do: {:error, reason}
  defp judge_idle({:ok, %{acquisition: id}}, _last_acq) when id <= 0, do: :zero

  defp judge_idle({:ok, %{acquisition: id}}, last_acq) when last_acq != nil and id < last_acq,
    do: :late

  defp judge_idle({:ok, %{acquisition: id}}, last_acq) when last_acq != nil and id == last_acq,
    do: {:known, id}

  defp judge_idle({:ok, %{start: start}}, _last_acq) when start != 0, do: :late
  defp judge_idle({:ok, r}, _last_acq), do: {:candidate, r}

  defp open_and_accept(ctx, channel, r) do
    case Common.safely(fn ->
           SecNodes.acquisition_recorded?(ctx.uuid, ctx.controller, r.acquisition)
         end) do
      {:ok, true} ->
        {:known, r.acquisition}

      {:ok, false} ->
        insert_open_and_accept(ctx, channel, r)

      {:error, error} ->
        Logger.warning(
          "Could not check existing acquisition #{r.acquisition} for #{ctx.controller}: " <>
            inspect(error, limit: 5)
        )

        :error
    end
  end

  defp insert_open_and_accept(ctx, channel, r) do
    cycle_id = Ecto.UUID.generate()

    open_row = %{
      id: cycle_id,
      sec_node_id: ctx.uuid,
      controller: ctx.controller,
      started_at: Common.from_seconds(r.acquisition),
      ended_at: nil,
      end_status_code: nil,
      end_status_text: nil,
      state: :open,
      complete: false,
      catch_up: false,
      acquisition: r.acquisition,
      sample_count: nil
    }

    case Common.safely(fn -> SecNodes.record_acquisition_cycle(open_row) end) do
      {:ok, _} ->
        Common.broadcast(ctx.uuid, cycle_id)
        send(ctx.recorder, {:cycle_opened, self(), cycle_id, r.acquisition})
        wrap_opened(cycle_id, r.acquisition, accept(ctx, cycle_id, channel, 0, r))

      {:error, error} ->
        Logger.warning(
          "Could not open acquisition cycle for #{ctx.controller}: #{inspect(error, limit: 5)}"
        )

        :error
    end
  end

  defp wrap_opened(cycle_id, _acq, {:ok, acq_id, pos, complete?}),
    do: {:open, cycle_id, acq_id, pos, complete?}

  defp wrap_opened(cycle_id, _acq, {:partial, acq_id, pos}),
    do: {:open_partial, cycle_id, acq_id, pos}

  defp wrap_opened(cycle_id, acq, {:new_acquisition, new_id}),
    do: {:open_new_acq, cycle_id, acq, new_id}

  defp poll_role(ctx, cycle_id, cycle_confirmed?, channel, acc) do
    from = Map.get(acc.pos, channel.role, 0)
    confirmed? = cycle_confirmed? or acc.seen != nil

    case poll_channel(ctx, cycle_id, channel, from, {acc.acquisition, confirmed?}, @late_replies) do
      {:ok, acquisition, pos, complete?} ->
        done = if complete?, do: MapSet.put(acc.done, channel.role), else: acc.done
        pos = Map.put(acc.pos, channel.role, pos)
        {:cont, %{acc | acquisition: acquisition, seen: acquisition, pos: pos, done: done}}

      {:error, acquisition, pos} ->
        {:cont, %{acc | acquisition: acquisition, pos: Map.put(acc.pos, channel.role, pos)}}

      {:partial, acquisition, pos} ->
        pos = Map.put(acc.pos, channel.role, pos)
        {:cont, %{acc | acquisition: acquisition, seen: acquisition, pos: pos}}

      {:new_acquisition, id} ->
        {:halt, %{acc | new_acquisition: id}}
    end
  end

  defp stored_pos(cycle_id, acquisition) do
    case Common.safely(fn -> SecNodes.acquisition_chunks(cycle_id) end) do
      {:ok, chunks} ->
        chunks
        |> Enum.filter(&(&1.acquisition == acquisition))
        |> Enum.group_by(& &1.role)
        |> Map.new(fn {role, cs} -> {role, Decode.stored_end(cs)} end)

      {:error, error} ->
        Logger.warning(
          "Could not read the chunks of cycle #{cycle_id}: #{inspect(error, limit: 5)}"
        )

        nil
    end
  end

  defp poll_channel(ctx, cycle_id, channel, pos, {acquisition, confirmed?} = known, late) do
    {reply, _bytes} =
      Common.measure(ctx.equipment_id, channel, fn -> since(ctx, channel, pos) end)

    case judge(reply, pos, acquisition, confirmed?) do
      {:new_acquisition, _id} = new ->
        new

      :late when late > 0 ->
        poll_channel(ctx, cycle_id, channel, pos, known, late - 1)

      :late ->
        {:error, acquisition, pos}

      {:accept, r} ->
        accept(ctx, cycle_id, channel, pos, r)

      {:error, reason} ->
        Logger.debug(
          "No chunk from #{channel.channel} for cycle #{cycle_id}: #{Common.describe(reason)}"
        )

        {:error, acquisition, pos}
    end
  end

  defp judge({:error, reason}, _pos, _acquisition, _confirmed?), do: {:error, reason}

  defp judge({:ok, %{acquisition: id}}, _pos, _acquisition, _confirmed?) when id <= 0,
    do: {:new_acquisition, 0}

  defp judge({:ok, %{acquisition: id}}, _pos, acquisition, _confirmed?)
       when id > acquisition,
       do: {:new_acquisition, id}

  defp judge({:ok, %{acquisition: id}}, _pos, acquisition, true)
       when id < acquisition,
       do: :late

  defp judge({:ok, %{acquisition: id}}, _pos, acquisition, false)
       when id < acquisition,
       do: {:new_acquisition, id}

  defp judge({:ok, r}, pos, _acquisition, _confirmed?),
    do: if(r.start == min(pos, r.total), do: {:accept, r}, else: :late)

  defp accept(ctx, cycle_id, channel, pos, r) do
    n = List.last(r.data.len)
    next = r.start + n

    if should_store_chunk?(n, r) and store_chunk(cycle_id, channel, r) != :ok do
      {:partial, r.acquisition, pos}
    else
      continue_after_chunk(ctx, cycle_id, channel, r, n, next)
    end
  end

  defp should_store_chunk?(n, r), do: n > 0 or (r.complete and r.total == 0)

  # cut at `_max_chunk`: more is waiting
  defp continue_after_chunk(ctx, cycle_id, channel, r, n, next) when next < r.total and n > 0 do
    case poll_channel(ctx, cycle_id, channel, next, {r.acquisition, true}, @late_replies) do
      {:error, acquisition, pos} -> {:partial, acquisition, pos}
      other -> other
    end
  end

  defp continue_after_chunk(_ctx, _cycle_id, _channel, r, _n, next) when next < r.total,
    do: {:partial, r.acquisition, next}

  defp continue_after_chunk(_ctx, _cycle_id, _channel, r, _n, next),
    do: {:ok, r.acquisition, next, r.complete}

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

    case Common.safely(fn -> SecNodes.store_acquisition_chunk(chunk) end) do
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

  # -- handling poll outcomes ----------------------------------------------------

  defp polled(state, :crashed) do
    active = state.active && %{state.active | pos: nil}
    %{state | poll: nil, active: active}
  end

  defp polled(state, {:idle, %{cycle_id: nil} = res}) do
    state = %{state | poll: nil}

    cond do
      res.saw_zero? ->
        %{state | last_acq: nil, idle_tries: 0}

      res.saw_known != nil ->
        %{state | last_acq: max_acq(state.last_acq, res.saw_known), idle_tries: 0}

      true ->
        %{state | idle_tries: max(state.idle_tries - 1, 0)}
    end
  end

  defp polled(state, {:idle, %{cycle_id: cycle_id} = res}) do
    state = %{state | poll: nil, idle_tries: 0}

    state =
      if state.active == nil do
        Finaliser.claim(cycle_id)
        %{state | active: new_active(cycle_id, res.acquisition)}
      else
        state
      end

    apply_progress(state, res)
  end

  defp polled(state, {:active, res}) do
    state = %{state | poll: nil}

    if match?(%{id: id} when id == res.id, state.active) do
      apply_progress(state, res)
    else
      state
    end
  end

  defp apply_progress(%{active: active} = state, res) do
    roles = Enum.map(state.channels, & &1.role)
    pos = res.pos || active.pos

    # the most samples any channel has: channels need not have the same number
    sample_count =
      if pos != nil and roles != [] and Enum.all?(roles, &Map.has_key?(pos, &1)),
        do: roles |> Enum.map(&pos[&1]) |> Enum.max(),
        else: active.sample_count

    updated = %{
      active
      | confirmed?: active.confirmed? or res.seen != nil,
        pos: pos,
        done: MapSet.union(active.done, res.done),
        sample_count: sample_count
    }

    state = %{
      state
      | active: updated,
        last_acq: max_acq(state.last_acq, res.seen)
    }

    # any channel's progress counts: the sample count (the most any has) can
    # stay while a lagging channel catches up
    decide(state, updated, res.new_acquisition, updated.pos != active.pos)
  end

  defp decide(state, active, id, _count_changed?) when id != nil do
    ended_by_new_acquisition(state, active, id)
  end

  defp decide(state, %{superseded?: true} = active, nil, _count_changed?) do
    state
    |> handoff(active, all_done?(state, active))
    |> Map.put(:poll_due?, true)
  end

  defp decide(state, %{state: :pending} = active, nil, count_changed?) do
    cond do
      all_done?(state, active) ->
        handoff(state, active, true)

      active.tries + 1 >= @poll_tries ->
        handoff(state, active, false)

      true ->
        updated = %{active | tries: active.tries + 1}
        state = %{state | active: updated}
        if count_changed?, do: enqueue(state, row(state, updated, :pending), false), else: state
    end
  end

  defp decide(state, %{state: :open} = active, nil, count_changed?) do
    cond do
      all_done?(state, active) and not running?(state) ->
        end_at_status_and_handoff(state, active, true)

      # the node sets `complete` on every channel at once: one channel done
      # means the acquisition ended, so bound the missing channels to @poll_tries
      MapSet.size(active.done) > 0 and not running?(state) ->
        ended = Common.not_before(state.status_at || DateTime.utc_now(), active.started_at)

        pending = %{
          active
          | state: :pending,
            ended_at: ended,
            end_status_code: state.status,
            end_status_text: state.status_text
        }

        %{state | active: pending}
        |> enqueue(row(state, pending, :pending), false)

      count_changed? ->
        enqueue(state, row(state, active, :open), false)

      true ->
        state
    end
  end

  defp ended_by_new_acquisition(state, active, id) do
    was_open? = active.state == :open
    ended = new_acquisition_end_time(state, active, id)
    active = adjust_ended_active(active, id, ended)
    whole? = all_done?(state, active)

    unless whole? do
      Logger.warning(
        "Acquisition cycle #{active.id} of #{state.controller} lost its end: " <>
          "the node has another acquisition"
      )
    end

    state
    |> reset_after_new_acquisition(active.acquisition, id, was_open?)
    |> handoff(active, whole?)
    |> maybe_repoll(id)
  end

  defp new_acquisition_end_time(state, active, id) do
    at =
      if id > 0,
        do: Common.from_seconds(id),
        else: state.status_at || DateTime.utc_now()

    Common.not_before(at, active.started_at)
  end

  defp adjust_ended_active(%{state: :open} = active, _id, ended) do
    %{active | state: :pending, ended_at: ended, end_status_code: nil, end_status_text: nil}
  end

  defp adjust_ended_active(%{state: :pending, ended_at: prev} = active, id, ended)
       when id > active.acquisition and prev != nil do
    if DateTime.compare(ended, prev) == :lt,
      do: %{active | ended_at: ended, end_status_code: nil, end_status_text: nil},
      else: active
  end

  defp adjust_ended_active(active, _id, _ended), do: active

  defp reset_after_new_acquisition(state, prev_acq, id, was_open?) do
    state = if id <= 0 or id < prev_acq, do: %{state | last_acq: nil}, else: state

    if id <= 0 and was_open?,
      do: %{state | status: nil, status_text: nil, status_at: nil},
      else: state
  end

  defp maybe_repoll(state, id) when id > 0, do: %{state | poll_due?: true}
  defp maybe_repoll(state, _id), do: state

  defp end_at_status_and_handoff(state, active, whole?) do
    ended = Common.not_before(state.status_at || DateTime.utc_now(), active.started_at)

    pending = %{
      active
      | state: :pending,
        ended_at: ended,
        end_status_code: state.status,
        end_status_text: state.status_text
    }

    handoff(state, pending, whole?)
  end

  # It stays claimed until the row is written: a sweep would finish it from
  # the row as it was
  defp handoff(state, active, whole?) do
    %{state | active: nil}
    |> enqueue(row(state, active, :pending, %{complete: whole?}), true)
  end

  # -- cycle helpers -------------------------------------------------------------

  defp new_active(cycle_id, acq_id) do
    %{
      id: cycle_id,
      acquisition: acq_id,
      started_at: Common.from_seconds(acq_id),
      ended_at: nil,
      end_status_code: nil,
      end_status_text: nil,
      state: :open,
      pos: %{},
      done: MapSet.new(),
      confirmed?: true,
      tries: 0,
      sample_count: nil,
      superseded?: false
    }
  end

  defp running?(%{status: code}) do
    code == nil or (Common.busy?(code) and not Common.preparing?(code))
  end

  defp all_done?(state, active) do
    Enum.all?(state.channels, &MapSet.member?(active.done, &1.role))
  end

  defp max_acq(last, nil), do: last
  defp max_acq(nil, id), do: id
  defp max_acq(last, id), do: max(last, id)

  # The finaliser leaves a cycle alone as long as it is claimed
  defp hand_over(cycle_id, channels) do
    Finaliser.release(cycle_id)
    Finaliser.enqueue(cycle_id, channels: channels)
  end

  defp row(state, active, cycle_state, extra \\ %{}) do
    Map.merge(
      %{
        id: active.id,
        sec_node_id: state.uuid,
        controller: state.controller,
        started_at: active.started_at,
        ended_at: active.ended_at,
        end_status_code: active.end_status_code,
        end_status_text: active.end_status_text,
        state: cycle_state,
        complete: false,
        catch_up: false,
        acquisition: active.acquisition,
        sample_count: active.sample_count
      },
      extra
    )
  end

  # -- writing cycle rows --------------------------------------------------------

  defp enqueue(state, %{id: id} = row, handoff?) do
    item = %{row: row, handoff: handoff?}

    writes =
      if Enum.any?(state.writes, &(&1.row.id == id)) do
        Enum.map(state.writes, fn
          %{row: %{id: ^id}, handoff: prev} -> %{row: row, handoff: prev or handoff?}
          other -> other
        end)
      else
        state.writes ++ [item]
      end

    %{state | writes: writes}
  end

  defp flush(%{in_flight: nil, retry_pending?: false, writes: [item | _]} = state) do
    task =
      Task.async(fn -> Common.safely(fn -> SecNodes.record_acquisition_cycle(item.row) end) end)

    %{state | in_flight: %{task: task, row: item.row, handoff: item.handoff}}
  end

  defp flush(state), do: state

  defp written(%{in_flight: %{row: row, handoff: in_flight_handoff?}} = state, result) do
    state = %{state | in_flight: nil}

    case result do
      {:ok, _} ->
        Common.broadcast(state.uuid, row.id)

        {handoff?, state} = done_writing(state, row, in_flight_handoff?)

        if handoff?, do: hand_over(row.id, state.channels)

        state

      {:error, error} ->
        if DBErrors.transient?(error) do
          Process.send_after(self(), :retry_write, @write_retry)
          %{state | retry_pending?: true}
        else
          Logger.error("Dropped an acquisition cycle change: #{inspect(error, limit: 5)}")
          {handoff?, state} = done_writing(state, row, in_flight_handoff?)
          if handoff?, do: Finaliser.release(row.id)
          state
        end
    end
  end

  # The head of the queue is done, unless a newer row replaced it meanwhile.
  # With it: whether the cycle goes to the finaliser now.
  defp done_writing(%{writes: [%{row: row, handoff: head?} | rest]} = state, row, handoff?),
    do: {handoff? or head?, %{state | writes: rest}}

  defp done_writing(state, _row, handoff?), do: {handoff?, state}

  defp drain(state, deadline) do
    state
    |> drain_in_flight(deadline)
    |> Enum.each(&drain_item(&1, state.channels, deadline))

    %{state | writes: [], in_flight: nil}
  end

  defp drain_in_flight(
         %{in_flight: %{task: task, row: row, handoff: in_flight_handoff?}} = state,
         deadline
       ) do
    case Task.yield(task, Common.remaining(deadline)) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _}} ->
        finish_drained_head(state, row, in_flight_handoff?)

      _ ->
        state.writes
    end
  end

  defp drain_in_flight(state, _deadline), do: state.writes

  defp finish_drained_head(
         %{writes: [%{row: row, handoff: head_handoff?} | rest]} = state,
         row,
         in_flight_handoff?
       ) do
    if in_flight_handoff? or head_handoff?, do: hand_over(row.id, state.channels)

    rest
  end

  defp finish_drained_head(state, row, in_flight_handoff?) do
    if in_flight_handoff?, do: hand_over(row.id, state.channels)
    state.writes
  end

  defp drain_item(%{row: row, handoff: handoff?}, channels, deadline) do
    task = Task.async(fn -> Common.safely(fn -> SecNodes.record_acquisition_cycle(row) end) end)

    if match?(
         {:ok, {:ok, _}},
         Task.yield(task, Common.remaining(deadline)) || Task.shutdown(task, :brutal_kill)
       ) and
         handoff? do
      hand_over(row.id, channels)
    end
  end
end
