defmodule SecantService.RecordingTrackerTest do
  # the clock and interval are global application settings
  use SecantService.DataCase, async: false

  import ExUnit.CaptureLog

  import SecantService.NodeFixtures,
    only: [
      unique_node_id: 0,
      send_value_update: 4,
      eventually: 1,
      set_recording_status: 1,
      set_recording_status: 2
    ]

  require Ash.Query

  alias SecantService.FakeNodeStatem
  alias SecantService.RecordingTracker
  alias SecantService.SecNodes
  alias SecantService.SecNodes.RecordingSpan
  alias SecantService.Topics

  @t0 1_795_000_000_000

  setup do
    # supervised, so it outlives the tracker (stopped first) in teardown
    clock = start_supervised!({Agent, fn -> {@t0, 0} end}, id: :clock)

    Application.put_env(:secant_service, :recording_tracker_clock, fn ->
      Agent.get(clock, & &1)
    end)

    # beats only when a test sends one
    Application.put_env(:secant_service, :recording_tracker_interval, 3_600_000)

    on_exit(fn ->
      Application.delete_env(:secant_service, :recording_tracker_clock)
      Application.delete_env(:secant_service, :recording_tracker_interval)
      Application.delete_env(:secant_service, :recording_tracker_stop_budget)
      Application.delete_env(:secant_service, :record_span)
    end)

    node = generate(sec_node())
    node_id = unique_node_id()
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.plot_data(node_id))

    %{clock: clock, node: node, node_id: node_id, node_db: %{node_id: node_id, uuid: node.uuid}}
  end

  # -- helpers ---------------------------------------------------------------------

  # time passes: both clocks, or only the wall clock (a suspend)
  defp pass(clock, ms), do: Agent.update(clock, fn {os, mono} -> {os + ms, mono + ms} end)
  defp suspend(clock, ms), do: Agent.update(clock, fn {os, mono} -> {os + ms, mono} end)
  defp now(clock), do: clock |> Agent.get(& &1) |> elem(0)

  defp node_state(ctx, overrides) do
    Map.merge(%{state: :initialized, active: true, uuid: ctx.node.uuid}, Map.new(overrides))
  end

  defp start_statem(ctx, overrides \\ []) do
    start_supervised!({FakeNodeStatem, {ctx.node_id, node_state(ctx, overrides), []}})
  end

  # `id`: a tracker started after one was killed takes another id, since
  # the test supervisor may not have removed the dead one yet
  defp start_tracker(ctx, id \\ :tracker) do
    pid =
      start_supervised!(
        Supervisor.child_spec({RecordingTracker, ctx.node_db}, id: id, restart: :temporary)
      )

    sync(pid)
    pid
  end

  defp report(ctx, pid, overrides) do
    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "state_change",
      {:state_change, Topics.node_address(ctx.node_id), node_state(ctx, overrides)}
    )

    sync(pid)
  end

  defp conn_state(ctx, pid, active) do
    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "secop_conn_state",
      {:conn_state, Topics.node_address(ctx.node_id), active}
    )

    sync(pid)
  end

  defp value(ctx, pid) do
    send_value_update(ctx.node_id, "m", "value", [1.0, %{t: 1.0}])
    sync(pid)
  end

  defp beat(pid) do
    send(pid, :beat)
    sync(pid)
  end

  defp sync(pid), do: :sys.get_state(pid)

  # the session's spans once every pending change is written
  defp spans(ctx, pid) do
    eventually(fn ->
      state = :sys.get_state(pid)
      state.pending == [] and state.in_flight == nil
    end)

    RecordingSpan
    |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid)
    # The fake clock can open a span at the instant the previous one closed:
    # ties go by ended_at, the open span last, or the order would be up to
    # Postgres
    |> Ash.Query.sort(started_at: :asc, ended_at: :asc_nils_last)
    |> Ash.read!()
  end

  defp ms(%DateTime{} = dt), do: DateTime.to_unix(dt, :millisecond)
  defp ms(nil), do: nil

  # -- opening ---------------------------------------------------------------------

  test "opens at once when the node is active at start, with no later value update", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    assert [%{ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.started_at) == @t0
    assert_receive {:recording, :resumed, @t0, nil}
  end

  test "a node inactive at start opens with the first value update after its activation", ctx do
    start_statem(ctx, active: false)
    pid = start_tracker(ctx)
    assert spans(ctx, pid) == []

    pass(ctx.clock, 5_000)
    conn_state(ctx, pid, true)
    assert spans(ctx, pid) == []

    pass(ctx.clock, 1_000)
    value(ctx, pid)
    assert [%{ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.started_at) == @t0 + 6_000
  end

  test "a node in a handshake at start is recorded from its first value, without a wait", ctx do
    pid = start_tracker(ctx)
    pass(ctx.clock, 3_000)
    # `active` can be of the connection before
    report(ctx, pid, [])
    assert spans(ctx, pid) == []

    pass(ctx.clock, 500)
    value(ctx, pid)
    assert [%{ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.started_at) == @t0 + 3_500
  end

  test "a reconnect opens at the first value update, not at the stale active report", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    pass(ctx.clock, 10_000)
    report(ctx, pid, state: :disconnected)
    assert [%{end_reason: :disconnected} = first] = spans(ctx, pid)
    assert ms(first.ended_at) == @t0 + 10_000
    assert_receive {:recording, :stopped, _, :disconnected}

    # reconnected, `active` still true from before; no values yet
    pass(ctx.clock, 60_000)
    report(ctx, pid, state: :initialized)
    assert [_closed] = spans(ctx, pid)

    pass(ctx.clock, 500)
    value(ctx, pid)
    assert [_closed, %{ended_at: nil} = second] = spans(ctx, pid)
    assert ms(second.started_at) == @t0 + 70_500
  end

  test "a value from before a quick reconnect doesn't reopen a span", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    value(ctx, pid)
    report(ctx, pid, state: :disconnected)
    pass(ctx.clock, 1_000)
    report(ctx, pid, state: :initialized)

    assert [%{end_reason: :disconnected}] = spans(ctx, pid)
  end

  test "deactivate and reactivate, with the first values just before the report", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    pass(ctx.clock, 10_000)
    conn_state(ctx, pid, false)
    assert [%{end_reason: :deactivated}] = spans(ctx, pid)

    # reactivated: the parser broadcasts values before the state machine
    # reports active, and no :initialized report comes
    pass(ctx.clock, 30_000)
    value(ctx, pid)
    pass(ctx.clock, 300)
    conn_state(ctx, pid, true)

    assert [_closed, %{ended_at: nil} = second] = spans(ctx, pid)
    assert ms(second.started_at) == @t0 + 40_000
  end

  test "a value in the same millisecond as the initialised connection opens a span", ctx do
    start_statem(ctx, state: :connected, active: false)
    pid = start_tracker(ctx)

    # from before the connection: it doesn't count
    value(ctx, pid)
    report(ctx, pid, state: :initialized, active: false)
    conn_state(ctx, pid, true)
    assert spans(ctx, pid) == []

    # a fast node: all its values come before the answer to `activate`, and
    # none after it
    report(ctx, pid, state: :connected, active: false)
    report(ctx, pid, state: :initialized, active: false)
    value(ctx, pid)
    conn_state(ctx, pid, true)

    assert [%{ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.started_at) == @t0
  end

  # -- closing ---------------------------------------------------------------------

  test "the state machine dying closes as disconnected, also after a restart", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    stop_supervised!(FakeNodeStatem.child_spec({ctx.node_id, nil, []}).id)
    sync(pid)
    assert [%{end_reason: :disconnected}] = spans(ctx, pid)

    # a new state machine, reconnected; monitored again on its report
    start_statem(ctx)
    report(ctx, pid, state: :initialized)
    value(ctx, pid)
    assert [_, %{ended_at: nil}] = spans(ctx, pid)

    stop_supervised!(FakeNodeStatem.child_spec({ctx.node_id, nil, []}).id)
    sync(pid)
    assert [_, %{end_reason: :disconnected}] = spans(ctx, pid)
  end

  test "a report under another uuid closes as stopped and opens nothing", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    report(ctx, pid, uuid: Ecto.UUID.generate())
    value(ctx, pid)

    assert [%{end_reason: :stopped}] = spans(ctx, pid)
  end

  test "a clean stop closes as stopped and tells the live plots", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    beat(pid)
    assert_receive {:recording, :resumed, _, nil}

    pass(ctx.clock, 5_000)
    stop_supervised!(:tracker)

    assert_receive {:recording, :stopped, stopped, :stopped}
    assert stopped == @t0 + 5_000

    assert [%{end_reason: :stopped} = span] =
             RecordingSpan |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid) |> Ash.read!()

    assert ms(span.ended_at) == @t0 + 5_000
  end

  # -- restarts --------------------------------------------------------------------

  test "a crashed tracker's span is carried on by the next one, under the same id", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    [%{id: id}] = spans(ctx, pid)

    Process.exit(pid, :kill)
    pass(ctx.clock, 5_000)
    pid = start_tracker(ctx, :restarted)
    beat(pid)

    assert [%{id: ^id, ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.alive_until) == @t0 + 5_000
  end

  test "a span left open long ago is closed at its last heartbeat as interrupted", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    pass(ctx.clock, 10_000)
    beat(pid)
    [_] = spans(ctx, pid)

    Process.exit(pid, :kill)
    pass(ctx.clock, 120_000)
    pid = start_tracker(ctx, :restarted)

    assert [%{end_reason: :interrupted} = old, %{ended_at: nil} = new] = spans(ctx, pid)
    assert ms(old.ended_at) == @t0 + 10_000
    assert ms(new.started_at) == @t0 + 130_000
  end

  test "a span of an earlier run is closed at its heartbeat, however recent that is", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    beat(pid)
    [%{id: id}] = spans(ctx, pid)

    # the service is killed and is back 10 s later
    Process.exit(pid, :kill)
    RecordingTracker.new_run()
    pass(ctx.clock, 10_000)
    pid = start_tracker(ctx, :restarted)

    assert [%{id: ^id, end_reason: :interrupted} = old, %{ended_at: nil} = new] = spans(ctx, pid)
    assert ms(old.ended_at) == @t0
    assert ms(new.started_at) == @t0 + 10_000
  end

  # a span of the session written to the database directly, as by another
  # copy of the service
  defp write_span(ctx, alive_until) do
    id = Ecto.UUID.generate()

    SecNodes.record_span!(%{
      id: id,
      sec_node_id: ctx.node.uuid,
      started_at: DateTime.from_unix!(@t0, :millisecond),
      alive_until: DateTime.from_unix!(alive_until, :millisecond)
    })

    id
  end

  test "a span of another run is left alone while another copy may be recording it", ctx do
    other = write_span(ctx, @t0)
    set_recording_status(:recording, confirmed?: false)
    pass(ctx.clock, 5_000)
    start_statem(ctx)
    pid = start_tracker(ctx)
    beat(pid)
    assert [%{id: ^other, ended_at: nil}] = spans(ctx, pid)

    set_recording_status(:recording)
    beat(pid)
    assert [%{id: ^other, end_reason: :interrupted}, %{ended_at: nil}] = spans(ctx, pid)
  end

  test "a span another copy has closed meanwhile is followed by a new one", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    [%{id: id} = span] = spans(ctx, pid)

    # another copy took over, and has ended
    SecNodes.record_span!(%{
      id: id,
      sec_node_id: ctx.node.uuid,
      started_at: span.started_at,
      alive_until: span.alive_until,
      ended_at: span.alive_until,
      end_reason: :interrupted
    })

    pass(ctx.clock, 60_000)
    beat(pid)
    assert [%{id: ^id, end_reason: :interrupted}, %{ended_at: nil} = new] = spans(ctx, pid)
    assert ms(new.started_at) == @t0 + 60_000

    pass(ctx.clock, 10_000)
    beat(pid)
    assert [_, %{ended_at: nil} = beaten] = spans(ctx, pid)
    assert ms(beaten.alive_until) == @t0 + 70_000
  end

  test "an open refused because a span of this run is open carries that one on", ctx do
    # the first write of a tracker that is killed arrives only after the
    # next tracker has looked for an open span
    test = self()

    Application.put_env(:secant_service, :record_span, fn row ->
      send(test, {:row, row})
      {:error, %DBConnection.ConnectionError{message: "down"}}
    end)

    start_statem(ctx)
    first = start_tracker(ctx)
    assert_receive {:row, %{id: id} = row}
    Process.exit(first, :kill)
    Application.delete_env(:secant_service, :record_span)
    stop_supervised!(FakeNodeStatem.child_spec({ctx.node_id, nil, []}).id)

    start_statem(ctx, active: false)
    pid = start_tracker(ctx, :restarted)
    SecNodes.record_span!(row)

    conn_state(ctx, pid, true)
    value(ctx, pid)
    pass(ctx.clock, 1_000)
    beat(pid)

    assert [%{id: ^id, ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.alive_until) == @t0 + 1_000
  end

  test "an open refused by a live span of another run leaves that one alone", ctx do
    start_statem(ctx, active: false)
    pid = start_tracker(ctx)
    other = write_span(ctx, @t0)

    conn_state(ctx, pid, true)
    value(ctx, pid)
    held(pid)
    pass(ctx.clock, 1_000)
    beat(pid)
    held(pid)

    assert [%{id: ^other, ended_at: nil} = span] = stored(ctx)
    assert ms(span.alive_until) == @t0

    # the other copy is done: ours is written, from where it began
    SecNodes.record_span!(%{
      id: other,
      sec_node_id: ctx.node.uuid,
      started_at: span.started_at,
      alive_until: span.alive_until,
      ended_at: span.alive_until,
      end_reason: :stopped
    })

    pass(ctx.clock, 1_000)
    beat(pid)

    assert [%{id: ^other, end_reason: :stopped}, %{ended_at: nil} = ours] = spans(ctx, pid)
    assert ms(ours.started_at) == @t0
    assert ms(ours.alive_until) == @t0 + 2_000
  end

  test "an open refused by a stale span of another run closes that one first", ctx do
    start_statem(ctx, active: false)
    pid = start_tracker(ctx)
    other = write_span(ctx, @t0)

    pass(ctx.clock, 60_000)
    conn_state(ctx, pid, true)
    value(ctx, pid)

    assert [%{id: ^other, end_reason: :interrupted} = old, %{ended_at: nil} = ours] =
             spans(ctx, pid)

    assert ms(old.ended_at) == @t0
    assert ms(ours.started_at) == @t0 + 60_000
  end

  # the refused open waits for the next heartbeat
  defp held(pid), do: eventually(fn -> :sys.get_state(pid).in_flight == :held end)

  # -- suspend ---------------------------------------------------------------------

  test "a suspend ends the span at its last heartbeat", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    pass(ctx.clock, 10_000)
    beat(pid)

    suspend(ctx.clock, 600_000)
    pass(ctx.clock, 10_000)
    beat(pid)

    assert [%{end_reason: :interrupted} = span] = spans(ctx, pid)
    assert ms(span.ended_at) == @t0 + 10_000
    assert_receive {:recording, :stopped, stopped, :interrupted}
    assert stopped == @t0 + 10_000

    # the next value update opens a new span
    pass(ctx.clock, 1_000)
    value(ctx, pid)
    assert [_, %{ended_at: nil} = new] = spans(ctx, pid)
    assert ms(new.started_at) == now(ctx.clock)
  end

  test "a busy server's late heartbeat is no suspend", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)

    pass(ctx.clock, 45_000)
    beat(pid)

    assert [%{ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.alive_until) == @t0 + 45_000
  end

  test "a disconnect noticed right after a resume doesn't extend the span", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    pass(ctx.clock, 10_000)
    beat(pid)

    suspend(ctx.clock, 600_000)
    report(ctx, pid, state: :disconnected)
    pass(ctx.clock, 10_000)
    beat(pid)

    assert [%{end_reason: :interrupted} = span] = spans(ctx, pid)
    assert ms(span.ended_at) == @t0 + 10_000
  end

  # -- the database ----------------------------------------------------------------

  test "writes that can't reach the database wait, and nothing is lost", ctx do
    calls = start_supervised!({Agent, fn -> 0 end})

    Application.put_env(:secant_service, :record_span, fn _row ->
      Agent.update(calls, &(&1 + 1))
      {:error, %DBConnection.ConnectionError{message: "down"}}
    end)

    start_statem(ctx)
    pid = start_tracker(ctx)

    # the database is down for a minute; heartbeats go on
    for _ <- 1..6 do
      pass(ctx.clock, 10_000)
      beat(pid)
    end

    assert Agent.get(calls, & &1) >= 2
    assert RecordingSpan |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid) |> Ash.read!() == []

    Application.delete_env(:secant_service, :record_span)
    beat(pid)

    assert [%{ended_at: nil} = span] = spans(ctx, pid)
    assert ms(span.started_at) == @t0
    assert ms(span.alive_until) == @t0 + 60_000
  end

  @down {:error, %DBConnection.ConnectionError{message: "down"}}

  # the session's spans as they are stored, in order
  defp stored(ctx) do
    RecordingSpan
    |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid)
    |> Ash.Query.sort(started_at: :asc)
    |> Ash.read!()
  end

  test "on stop, a write that fails is tried again", ctx do
    start_statem(ctx)
    pid = start_tracker(ctx)
    assert [%{ended_at: nil}] = spans(ctx, pid)

    # one failed answer, one crash, then the database is back
    calls = start_supervised!({Agent, fn -> 0 end})

    Application.put_env(:secant_service, :record_span, fn row ->
      case Agent.get_and_update(calls, &{&1, &1 + 1}) do
        0 -> @down
        1 -> exit(:no_connection)
        _ -> SecNodes.record_span(row)
      end
    end)

    pass(ctx.clock, 5_000)
    log = capture_log(fn -> stop_supervised!(:tracker) end)

    assert Agent.get(calls, & &1) == 3
    refute log =~ "Could not write"
    assert [%{end_reason: :stopped} = span] = stored(ctx)
    assert ms(span.ended_at) == @t0 + 5_000
  end

  test "on stop, a change the database refuses doesn't take the others with it", ctx do
    Application.put_env(:secant_service, :record_span, fn _row -> @down end)
    start_statem(ctx)
    pid = start_tracker(ctx)

    # a second span, while the first is not written yet
    pass(ctx.clock, 10_000)
    conn_state(ctx, pid, false)
    pass(ctx.clock, 10_000)
    conn_state(ctx, pid, true)
    value(ctx, pid)
    assert [%{id: refused}, %{id: kept}] = :sys.get_state(pid).pending

    Application.put_env(:secant_service, :record_span, fn
      %{id: ^refused} -> {:error, %RuntimeError{message: "refused"}}
      row -> SecNodes.record_span(row)
    end)

    log = capture_log(fn -> stop_supervised!(:tracker) end)

    assert log =~ "Dropped a recording span change of #{ctx.node.uuid}: refused"
    assert [%{id: ^kept, end_reason: :stopped}] = stored(ctx)
  end

  test "on stop, it gives up in time and says why", ctx do
    Application.put_env(:secant_service, :recording_tracker_stop_budget, 250)
    Application.put_env(:secant_service, :record_span, fn _row -> @down end)
    start_statem(ctx)
    start_tracker(ctx)

    log = capture_log(fn -> stop_supervised!(:tracker) end)

    assert log =~ "Could not write 1 recording span changes of #{ctx.node.uuid} on stop: down"
  end
end
