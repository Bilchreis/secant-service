defmodule SecantService.AcquisitionRecorderTest do
  # application settings (retry delays) are global
  use SecantService.DataCase, async: false

  import ExUnit.CaptureLog

  import SecantService.NodeFixtures,
    only: [unique_node_id: 0, send_value_update: 4, eventually: 1]

  require Ash.Query

  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder
  alias SecantService.AcquisitionRecorder.EndOfCycle
  alias SecantService.CycleOutage
  alias SecantService.FakeNodeStatem
  alias SecantService.FakeNodeValues
  alias SecantService.RowQueue
  alias SecantService.SecNodes
  alias SecantService.SecNodes.{AcquisitionChannelData, AcquisitionCycle}
  alias SecantService.Topics

  # in the future, so no end looks like one resent after a reconnect
  @t0 4_000_000_000.0
  @roles %{"t" => "queue_t", "u" => "queue_u", "i" => "queue_i"}

  setup do
    Application.put_env(:secant_service, :acquisition_retry_delays, [0, 0])
    on_exit(fn -> Application.delete_env(:secant_service, :acquisition_retry_delays) end)

    node = generate(sec_node())
    node_id = unique_node_id()
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.acquisition_cycles(node.uuid))

    node_db = %{
      node_id: node_id,
      uuid: node.uuid,
      equipment_id: node.equipment_id,
      modules: modules(maxlen: 1_000)
    }

    %{node: node, node_id: node_id, node_db: node_db}
  end

  # -- helpers ---------------------------------------------------------------------

  defp modules(opts) do
    result = %{
      "type" => "array",
      "maxlen" => Keyword.fetch!(opts, :maxlen),
      "members" => %{"type" => "double"}
    }

    controller = %{
      name: "queue",
      interface_classes: ["AcquisitionController"],
      custom_properties: %{"acquisition_channels" => @roles},
      commands: [],
      parameters: []
    }

    channels =
      for {_role, name} <- @roles do
        %{
          name: name,
          interface_classes: ["AcquisitionChannel", "Readable"],
          custom_properties: %{},
          commands: [%{name: "_get_data", argument: nil, result: result}],
          parameters: []
        }
      end

    [controller | channels]
  end

  # what get_data of each channel returns: 4 samples, i = 2u
  @data %{
    "queue_t" => [0.0, 0.5, 1.0, 1.5],
    "queue_u" => [1.0, 1.1, 1.2, 1.3],
    "queue_i" => [2.0, 2.2, 2.4, 2.6]
  }

  defp start_statem(ctx, overrides \\ []) do
    state =
      Map.merge(%{state: :initialized, active: true, uuid: ctx.node.uuid}, Map.new(overrides))

    start_supervised!({FakeNodeStatem, {ctx.node_id, state, []}})
    reply_with(ctx, @data)
  end

  defp reply_with(ctx, data) do
    FakeNodeStatem.set_reply(ctx.node_id, :do, fn {:do, module, command, _} ->
      case Map.fetch(data, module) do
        {:ok, {:reply, reply}} -> reply
        {:ok, values} -> {:done, module, command, [wire(values), %{t: @t0}]}
        :error -> {:error, :not_found}
      end
    end)
  end

  # what the client hands over: keys that already exist as atoms become atoms
  # (`decode_report` in `SecantClient.Parser`)
  defp wire(value),
    do: value |> Jason.encode!() |> Jason.decode!(keys: &existing_atom_or_string/1)

  defp existing_atom_or_string(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> key
  end

  defp start_values(ctx, code, t) do
    values = %{"queue" => %{"status" => %{data_report: [[code, "status"], %{t: t}]}}}
    start_supervised!({FakeNodeValues, {ctx.node_id, values}})
  end

  defp start_recorder(ctx, id \\ :recorder) do
    pid =
      start_supervised!(
        Supervisor.child_spec({EndOfCycle, ctx.node_db}, id: id, restart: :temporary)
      )

    :sys.get_state(pid)
    pid
  end

  defp status(ctx, pid, code, t, text \\ "status") do
    send_value_update(ctx.node_id, "queue", "status", [[code, text], %{t: t}])
    :sys.get_state(pid)
  end

  defp conn_state(ctx, pid, active) do
    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "secop_conn_state",
      {:conn_state, Topics.node_address(ctx.node_id), active}
    )

    :sys.get_state(pid)
  end

  # the client reports a state of the node
  defp report(ctx, pid, overrides) do
    state =
      Map.merge(%{state: :initialized, active: true, uuid: ctx.node.uuid}, Map.new(overrides))

    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "state_change",
      {:state_change, Topics.node_address(ctx.node_id), state}
    )

    :sys.get_state(pid)
  end

  # the session's cycles once nothing is being fetched or written
  defp cycles(ctx, pid) do
    eventually(fn ->
      state = :sys.get_state(pid)
      state.fetch == nil and RowQueue.rows(state.writes) == []
    end)

    AcquisitionCycle
    |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid)
    |> Ash.Query.sort(started_at: :asc)
    |> Ash.Query.load(:channel_roles)
    |> Ash.read!()
  end

  defp channel_data(cycle_id) do
    AcquisitionChannelData
    |> Ash.Query.filter(cycle_id == ^cycle_id)
    |> Ash.Query.sort(role: :asc)
    |> Ash.Query.load([:data, :thin])
    |> Ash.read!()
  end

  defp gets(ctx),
    do: for({:do, module, cmd, _} <- FakeNodeStatem.requests(ctx.node_id), do: {module, cmd})

  defp dt(t), do: DateTime.from_unix!(round(t * 1_000_000), :microsecond)

  # -- detection -------------------------------------------------------------------

  test "is not started for a node without recordable channels", ctx do
    node_db = %{ctx.node_db | modules: [hd(ctx.node_db.modules)]}
    assert :ignore = AcquisitionRecorder.init(node_db)
    assert :ignore = EndOfCycle.init(node_db)
  end

  # -- cycles ------------------------------------------------------------------------

  describe "cycles" do
    setup ctx do
      start_statem(ctx)
      %{pid: start_recorder(ctx)}
    end

    test "IDLE to BUSY opens a cycle at the status time", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)

      assert [%{state: :open, controller: "queue", started_at: started}] = cycles(ctx, pid)
      assert started == dt(@t0 + 1)
      assert gets(ctx) == []
    end

    test "prepare opens no cycle", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 340, @t0 + 1)
      status(ctx, pid, 150, @t0 + 2)

      assert cycles(ctx, pid) == []
    end

    test "hold and continue are one cycle", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 150, @t0 + 2)
      status(ctx, pid, 300, @t0 + 3)
      status(ctx, pid, 100, @t0 + 4, "done")

      assert [cycle] = cycles(ctx, pid)
      assert cycle.started_at == dt(@t0 + 1)
      assert cycle.ended_at == dt(@t0 + 4)
      assert {cycle.end_status_code, cycle.end_status_text} == {100, "done"}
    end

    test "stop while held ends the cycle", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 150, @t0 + 2)
      status(ctx, pid, 100, @t0 + 3)

      assert [%{ended_at: ended}] = cycles(ctx, pid)
      assert ended == dt(@t0 + 3)
    end

    test "ending in ERROR records the end status", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 400, @t0 + 2, "overload")

      assert [%{end_status_code: 400, end_status_text: "overload"}] = cycles(ctx, pid)
    end

    test "a repeated status is ignored", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 300, @t0 + 2)
      status(ctx, pid, 100, @t0 + 3)

      assert [%{started_at: started}] = cycles(ctx, pid)
      assert started == dt(@t0 + 1)
    end

    test "each change is broadcast", %{pid: pid} = ctx do
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      [%{id: id}] = cycles(ctx, pid)
      uuid = ctx.node.uuid
      assert_receive {:acquisition_cycle, ^uuid, ^id}
    end
  end

  # -- fetching ----------------------------------------------------------------------

  describe "fetching" do
    test "one get_data per channel at the end, none while BUSY", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      assert [%{state: :open}] = cycles(ctx, pid)
      assert gets(ctx) == []

      status(ctx, pid, 100, @t0 + 2)

      assert [cycle] = cycles(ctx, pid)

      assert %{state: :done, complete: true, truncated: false, sample_count: 4, catch_up: false} =
               cycle

      assert cycle.channel_roles == ["i", "t", "u"]
      assert Enum.sort(gets(ctx)) == Enum.sort(for {_, m} <- @roles, do: {m, "_get_data"})

      rows = channel_data(cycle.id)
      assert Enum.map(rows, & &1.role) == ["i", "t", "u"]
      t = Enum.find(rows, &(&1.role == "t"))
      assert {t.elementtype, t.len, t.thin_stride} == {"<f8", [4], 1}

      assert Decode.to_numbers("<f8", Decode.decode(t.encoding, "<f8", t.data)) ==
               @data["queue_t"]

      # every sample is in data already
      assert t.thin == nil
      assert Enum.all?(rows, &(&1.byte_size == byte_size(&1.data)))
      assert cycle.data_bytes == Enum.sum(Enum.map(rows, & &1.byte_size))
    end

    @tag :capture_log
    test "a failing channel leaves the cycle incomplete, the others stored", ctx do
      start_statem(ctx)
      reply_with(ctx, Map.put(@data, "queue_i", {:reply, {:error_do, "InternalError"}}))
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert [%{state: :done, complete: false, channel_roles: ["t", "u"]}] = cycles(ctx, pid)
      # three attempts at queue_i
      assert Enum.count(gets(ctx), &(&1 == {"queue_i", "_get_data"})) == 3
    end

    test "samples are stored again when no process of the database was there", ctx do
      start_statem(ctx)
      calls = start_supervised!({Agent, fn -> 0 end})

      Application.put_env(:secant_service, :acquisition_store_channel, fn row ->
        if Agent.get_and_update(calls, &{&1, &1 + 1}) == 0, do: exit({:noproc, :checkout})
        SecNodes.store_acquisition_channel_data(row)
      end)

      on_exit(fn -> Application.delete_env(:secant_service, :acquisition_store_channel) end)
      pid = start_recorder(ctx)
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert [%{state: :done, complete: true, channel_roles: ["i", "t", "u"]}] = cycles(ctx, pid)
    end

    test "a channel that always times out is missing, logged and counted", ctx do
      start_statem(ctx)
      reply_with(ctx, Map.put(@data, "queue_i", {:reply, {:error, :timeout}}))
      pid = start_recorder(ctx)

      test_pid = self()
      handler = "fetch-#{inspect(test_pid)}"

      :telemetry.attach(
        handler,
        [:secant_service, :acquisition_recorder, :fetch],
        fn _event, measurements, metadata, _ ->
          send(test_pid, {:fetch, measurements, metadata})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      log =
        capture_log(fn ->
          status(ctx, pid, 100, @t0)
          status(ctx, pid, 300, @t0 + 1)
          status(ctx, pid, 100, @t0 + 2)
          assert [%{complete: false, channel_roles: ["t", "u"]}] = cycles(ctx, pid)
        end)

      assert log =~ "queue_i:_get_data"
      assert log =~ "no reply within the command timeout"
      assert_received {:fetch, %{duration: _}, %{channel: "queue_i", result: :timeout}}
      assert_received {:fetch, %{bytes: 32}, %{channel: "queue_t", result: :ok}}
    end

    @tag :capture_log
    test "a BUSY status before the fetch result discards it", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)
      FakeNodeStatem.hold(ctx.node_id, :do)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)
      eventually(fn -> gets(ctx) != [] end)

      # go: a new cycle starts while the old one is being fetched
      status(ctx, pid, 300, @t0 + 3)
      FakeNodeStatem.release(ctx.node_id, :do)

      assert [old, new] = cycles(ctx, pid)
      assert %{state: :done, complete: false, channel_roles: []} = old
      assert %{state: :open, started_at: started} = new
      assert started == dt(@t0 + 3)
      assert channel_data(old.id) == []
    end

    test "channels of unequal lengths keep all their samples", ctx do
      start_statem(ctx)
      reply_with(ctx, Map.put(@data, "queue_i", [2.0, 2.2, 2.4]))
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert [%{id: id, complete: true, sample_count: 4}] = cycles(ctx, pid)

      assert [%{role: "i", len: [3]}, %{role: "t", len: [4]}, %{role: "u", len: [4]}] =
               channel_data(id)
    end

    test "a full buffer marks the cycle truncated", ctx do
      start_statem(ctx)
      ctx = put_in(ctx.node_db.modules, modules(maxlen: 4))
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert [%{truncated: true, complete: true}] = cycles(ctx, pid)
    end
  end

  # -- catch-up ----------------------------------------------------------------------

  describe "restart and reconnect" do
    defp left(ctx, attrs) do
      SecNodes.record_acquisition_cycle!(
        Map.merge(
          %{
            id: Ecto.UUID.generate(),
            sec_node_id: ctx.node.uuid,
            controller: "queue",
            started_at: dt(@t0 + 1)
          },
          Map.new(attrs)
        )
      )
    end

    test "an open cycle of an idle controller ends at its status and is caught up", ctx do
      %{id: id} = left(ctx, state: :open)
      start_statem(ctx)
      start_values(ctx, 100, @t0 + 5)
      pid = start_recorder(ctx)

      assert [%{id: ^id, state: :done, catch_up: true, complete: true, ended_at: ended}] =
               cycles(ctx, pid)

      assert ended == dt(@t0 + 5)
    end

    @tag :capture_log
    test "a pending cycle of a busy controller gets no data, and the new one opens", ctx do
      %{id: id} = left(ctx, state: :pending, ended_at: dt(@t0 + 2))
      start_statem(ctx)
      start_values(ctx, 300, @t0 + 7)
      pid = start_recorder(ctx)

      assert [%{id: ^id, state: :done, complete: false, channel_roles: []}, new] =
               cycles(ctx, pid)

      assert %{state: :open, started_at: started} = new
      assert started == dt(@t0 + 7)
      assert gets(ctx) == []
    end

    test "an open cycle of a busy controller stays open", ctx do
      %{id: id} = left(ctx, state: :open)
      start_statem(ctx)
      start_values(ctx, 300, @t0 + 1)
      pid = start_recorder(ctx)

      assert [%{id: ^id, state: :open}] = cycles(ctx, pid)
      assert gets(ctx) == []
    end

    test "nothing is fetched while the node is inactive", ctx do
      start_statem(ctx, active: false)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert [%{state: :pending}] = cycles(ctx, pid)
      assert gets(ctx) == []

      # `activate` resends every value before the node is active
      conn_state(ctx, pid, true)
      status(ctx, pid, 100, @t0 + 2)

      assert [%{state: :done, complete: true, catch_up: true}] = cycles(ctx, pid)
    end

    test "after a reconnect nothing is fetched before the node resends its status", ctx do
      start_statem(ctx, active: false)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      # the rows are written: only the status could hold the fetch back
      eventually(fn -> RowQueue.rows(:sys.get_state(pid).writes) == [] end)

      # another client started an acquisition while this one was away
      report(ctx, pid, state: :disconnected)
      # the client keeps `active` across a disconnect
      report(ctx, pid, state: :initialized)
      assert %{fetch: nil} = :sys.get_state(pid)
      status(ctx, pid, 300, @t0 + 5)

      assert gets(ctx) == []
      assert [%{state: :done, sample_count: nil}, %{state: :open}] = cycles(ctx, pid)
    end

    # the service starts, then the node connects: it sends its values, and is
    # active after that. An idle controller sends its status only once.
    defp connects(ctx, pid, code, t) do
      report(ctx, pid, state: :connected, active: false)
      report(ctx, pid, state: :initialized, active: false)
      status(ctx, pid, code, t)
      assert gets(ctx) == []
      conn_state(ctx, pid, true)
    end

    test "a cycle that ended while the service was down is fetched once", ctx do
      %{id: id} = left(ctx, state: :open)
      start_statem(ctx, state: :disconnected, active: false)
      pid = start_recorder(ctx)
      connects(ctx, pid, 100, @t0 + 5)

      assert [%{id: ^id, state: :done, catch_up: true, complete: true} = cycle] =
               cycles(ctx, pid)

      assert cycle.ended_at == dt(@t0 + 5)
      assert length(gets(ctx)) == 3
    end

    test "a cycle that ended before the stop without being fetched is fetched once", ctx do
      %{id: id} = left(ctx, state: :pending, ended_at: dt(@t0 + 2), end_status_code: 100)
      start_statem(ctx, state: :disconnected, active: false)
      pid = start_recorder(ctx)
      connects(ctx, pid, 100, @t0 + 2)

      assert [%{id: ^id, state: :done, catch_up: true, complete: true} = cycle] =
               cycles(ctx, pid)

      assert cycle.ended_at == dt(@t0 + 2)
      assert length(gets(ctx)) == 3
    end

    test "a status sent just before the recorder started is read once the node is active", ctx do
      %{id: id} = left(ctx, state: :open)
      start_statem(ctx, active: false)
      start_values(ctx, 100, @t0 + 5)
      pid = start_recorder(ctx)
      assert [%{state: :open}] = cycles(ctx, pid)

      conn_state(ctx, pid, true)
      assert [%{id: ^id, state: :done, catch_up: true, complete: true}] = cycles(ctx, pid)
    end

    test "a status of the node's next session is ignored", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)
      status(ctx, pid, 100, @t0)

      # the description changed while these services still run
      report(ctx, pid, uuid: Ecto.UUID.generate())
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert cycles(ctx, pid) == []
      assert gets(ctx) == []
    end

    test "nor does one of a session that began before the recorder started count", ctx do
      %{id: id} = left(ctx, state: :open)
      start_statem(ctx, uuid: Ecto.UUID.generate())
      start_values(ctx, 100, @t0 + 1)
      pid = start_recorder(ctx)
      status(ctx, pid, 300, @t0 + 2)
      status(ctx, pid, 100, @t0 + 3)

      assert [%{id: ^id, state: :open, ended_at: nil}] = cycles(ctx, pid)
      assert gets(ctx) == []
    end

    test "a cycle that ended during a disconnect is caught up after it", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      conn_state(ctx, pid, false)
      conn_state(ctx, pid, true)

      # the node resends its status, stamped when it changed: before the reconnect
      past = DateTime.to_unix(DateTime.utc_now(), :microsecond) / 1_000_000 - 60
      status(ctx, pid, 100, past)

      assert [%{state: :done, catch_up: true}] = cycles(ctx, pid)
    end
  end

  # -- robustness --------------------------------------------------------------------

  describe "robustness" do
    @tag :capture_log
    test "a new cycle stops a fetch waiting to retry: no get_data during it", ctx do
      Application.put_env(:secant_service, :acquisition_retry_delays, [60_000])
      start_statem(ctx)
      reply_with(ctx, Map.put(@data, "queue_t", {:reply, {:error, :timeout}}))
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)
      eventually(fn -> gets(ctx) != [] end)

      # go, while the task waits to retry queue_t
      status(ctx, pid, 300, @t0 + 3)

      assert [old, %{state: :open}] = cycles(ctx, pid)
      assert %{state: :done, complete: false, channel_roles: []} = old
      assert gets(ctx) == [{"queue_t", "_get_data"}]
    end

    test "a fetch allowed to store finishes when the node disconnects", ctx do
      start_statem(ctx)
      test_pid = self()

      Application.put_env(:secant_service, :acquisition_store_channel, fn row ->
        send(test_pid, {:storing, self()})
        receive do: (:go_on -> :ok)
        SecNodes.store_acquisition_channel_data(row)
      end)

      on_exit(fn -> Application.delete_env(:secant_service, :acquisition_store_channel) end)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)
      assert_receive {:storing, task}

      conn_state(ctx, pid, false)
      send(task, :go_on)

      for _ <- 1..2 do
        assert_receive {:storing, ^task}
        send(task, :go_on)
      end

      assert [%{state: :done, complete: true, channel_roles: ["i", "t", "u"]}] = cycles(ctx, pid)
    end

    test "an open cycle carried across a disconnect is a catch-up", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      conn_state(ctx, pid, false)
      conn_state(ctx, pid, true)
      status(ctx, pid, 100, @t0 + 5)

      assert [%{state: :done, complete: true, catch_up: true}] = cycles(ctx, pid)
    end

    test "a status time out of range counts as now", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, 1.0e30)
      # not even convertible to µs
      status(ctx, pid, 300, 1.0e308)

      assert [%{state: :open, started_at: started}] = cycles(ctx, pid)
      assert DateTime.diff(DateTime.utc_now(), started) < 60
    end

    test "reading the unfinished cycles at start is retried", ctx do
      %{id: id} = left(ctx, state: :open)
      calls = :counters.new(1, [])

      Application.put_env(:secant_service, :acquisition_settle_retry, 0)

      Application.put_env(:secant_service, :acquisition_read_unfinished, fn uuid ->
        :counters.add(calls, 1, 1)

        case :counters.get(calls, 1) do
          1 -> exit(:noproc)
          2 -> {:error, %DBConnection.ConnectionError{message: "connection refused"}}
          _ -> SecNodes.unfinished_acquisition_cycles(uuid)
        end
      end)

      on_exit(fn ->
        Application.delete_env(:secant_service, :acquisition_settle_retry)
        Application.delete_env(:secant_service, :acquisition_read_unfinished)
      end)

      start_statem(ctx)
      start_values(ctx, 300, @t0 + 1)

      log =
        capture_log(fn ->
          pid = start_recorder(ctx)
          eventually(fn -> :sys.get_state(pid).started? end)
          # the cycle left open is adopted, not opened a second time
          assert [%{id: ^id, state: :open}] = cycles(ctx, pid)
        end)

      assert log =~ "trying again"
      assert :counters.get(calls, 1) == 3
    end

    test "a read error that would repeat is not retried: the running cycle is recorded", ctx do
      Application.put_env(:secant_service, :acquisition_read_unfinished, fn _uuid ->
        {:error, %RuntimeError{message: "bad row"}}
      end)

      on_exit(fn -> Application.delete_env(:secant_service, :acquisition_read_unfinished) end)
      start_statem(ctx)
      start_values(ctx, 300, @t0 + 1)

      log =
        capture_log(fn ->
          pid = start_recorder(ctx)
          assert [%{state: :open, started_at: started}] = cycles(ctx, pid)
          assert started == dt(@t0 + 1)

          status(ctx, pid, 100, @t0 + 2)
          assert [%{state: :done, complete: true}] = cycles(ctx, pid)
        end)

      assert log =~ "recording them without"
      refute log =~ "trying again"
    end

    test "a stale may_store of a stopped fetch doesn't grant the next one", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)
      FakeNodeStatem.hold(ctx.node_id, :do)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)
      eventually(fn -> gets(ctx) != [] end)
      %{fetch: %{cycle: %{id: cycle_id}, task: first}} = :sys.get_state(pid)

      # the stopped task's question arrives after the next fetch started
      conn_state(ctx, pid, false)
      conn_state(ctx, pid, true)
      status(ctx, pid, 100, @t0 + 2)
      %{fetch: %{task: second}} = :sys.get_state(pid)
      assert second.pid != first.pid
      send(pid, {:may_store, first.pid, cycle_id})

      assert %{fetch: %{granted?: false}} = :sys.get_state(pid)
      FakeNodeStatem.release(ctx.node_id, :do)
      assert [%{state: :done, complete: true}] = cycles(ctx, pid)
    end

    test "stopping lets a fetch that is storing finish", ctx do
      start_statem(ctx)
      test_pid = self()

      Application.put_env(:secant_service, :acquisition_store_channel, fn row ->
        send(test_pid, {:storing, self()})
        receive do: (:go_on -> :ok)
        SecNodes.store_acquisition_channel_data(row)
      end)

      on_exit(fn -> Application.delete_env(:secant_service, :acquisition_store_channel) end)
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)
      assert_receive {:storing, task}

      ref = Process.monitor(pid)
      stopper = Task.async(fn -> GenServer.stop(pid) end)

      for _ <- 1..3 do
        send(task, :go_on)
        receive do: ({:storing, ^task} -> :ok), after: (100 -> :ok)
      end

      Task.await(stopper)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}

      assert [%{state: :done, complete: true, channel_roles: ["i", "t", "u"]}] =
               AcquisitionCycle
               |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid)
               |> Ash.Query.load(:channel_roles)
               |> Ash.read!()
    end

    test "on a stop, a write that fails is tried again", ctx do
      start_statem(ctx)
      pid = start_recorder(ctx)
      status(ctx, pid, 100, @t0)
      CycleOutage.fail_writes(2)
      status(ctx, pid, 300, @t0 + 1)
      eventually(fn -> :sys.get_state(pid).writes.paused? end)

      GenServer.stop(pid)
      assert CycleOutage.writes() == 3
      assert [%{state: :open, started_at: at}] = Ash.read!(AcquisitionCycle)
      assert at == dt(@t0 + 1)
    end

    test "on a stop during an outage, a fetch that is storing finishes and nothing is lost",
         ctx do
      start_statem(ctx)
      test_pid = self()

      Application.put_env(:secant_service, :acquisition_store_channel, fn row ->
        send(test_pid, {:storing, self()})
        receive do: (:go_on -> :ok)
        SecNodes.store_acquisition_channel_data(row)
      end)

      on_exit(fn -> Application.delete_env(:secant_service, :acquisition_store_channel) end)
      pid = start_recorder(ctx)
      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)
      assert_receive {:storing, task}

      # the next cycle can't be written for about 1.5 s
      CycleOutage.fail_writes(5)
      status(ctx, pid, 300, @t0 + 3)
      eventually(fn -> :sys.get_state(pid).writes.paused? end)
      for _ <- 1..3, do: send(task, :go_on)
      GenServer.stop(pid)

      assert [%{state: :done, complete: true}, %{state: :open}] =
               AcquisitionCycle |> Ash.Query.sort(started_at: :asc) |> Ash.read!()
    end

    @tag :capture_log
    test "of unfinished cycles with the same start the one recorded last is the newest", ctx do
      %{id: first} = left(ctx, state: :pending, ended_at: dt(@t0 + 2))
      %{id: second} = left(ctx, state: :pending, ended_at: dt(@t0 + 3))

      start_statem(ctx)
      start_values(ctx, 100, @t0 + 5)
      pid = start_recorder(ctx)

      by_id = Map.new(cycles(ctx, pid), &{&1.id, &1})
      assert %{complete: false, channel_roles: []} = by_id[first]
      assert %{complete: true, channel_roles: ["i", "t", "u"]} = by_id[second]
    end

    @tag :capture_log
    test "of several unfinished cycles of a controller only the newest gets data", ctx do
      %{id: older} = left(ctx, state: :pending, ended_at: dt(@t0 + 2))

      %{id: newer} =
        left(ctx, state: :pending, started_at: dt(@t0 + 3), ended_at: dt(@t0 + 4))

      start_statem(ctx)
      start_values(ctx, 100, @t0 + 5)
      pid = start_recorder(ctx)

      assert [%{id: ^older} = a, %{id: ^newer} = b] = cycles(ctx, pid)
      assert %{state: :done, complete: false, channel_roles: []} = a
      assert %{state: :done, complete: true, channel_roles: ["i", "t", "u"]} = b
    end

    test "a matrix channel is stored as sent", ctx do
      result = %{
        "type" => "matrix",
        "elementtype" => "<f8",
        "names" => ["x", "y"],
        "maxlen" => [10, 10]
      }

      modules =
        Enum.map(ctx.node_db.modules, fn
          %{commands: [command]} = m -> %{m | commands: [%{command | result: result}]}
          m -> m
        end)

      ctx = put_in(ctx.node_db.modules, modules)
      floats = for x <- 1..6, into: <<>>, do: <<x * 1.0::float-little-64>>
      matrix = %{"len" => [2, 3], "blob" => Base.encode64(floats)}

      start_statem(ctx)
      reply_with(ctx, Map.new(@roles, fn {_role, name} -> {name, matrix} end))
      pid = start_recorder(ctx)

      status(ctx, pid, 100, @t0)
      status(ctx, pid, 300, @t0 + 1)
      status(ctx, pid, 100, @t0 + 2)

      assert [cycle] = cycles(ctx, pid)

      assert %{state: :done, complete: true, truncated: false, sample_count: 3} = cycle

      assert [%{elementtype: "<f8", len: [2, 3], thin: nil, thin_stride: nil} = row | _] =
               channel_data(cycle.id)

      assert Decode.decode(row.encoding, "<f8", row.data) == floats
    end
  end
end
