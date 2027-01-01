defmodule SecantService.AcquisitionRecorderIncrementalTest do
  # application settings (poll interval) are global
  use SecantService.DataCase, async: false

  import SecantService.NodeFixtures,
    only: [unique_node_id: 0, send_value_update: 4, eventually: 1]

  require Ash.Query

  alias SecantService.AcquisitionData
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.Incremental
  alias SecantService.{CycleOutage, FakeNodeStatem, FinaliserJobs, RowQueue}
  alias SecantService.SecNodes
  alias SecantService.SecNodes.{AcquisitionChannelChunk, AcquisitionChannelData, AcquisitionCycle}

  # in the future, so no end looks like one resent after a reconnect
  @t0 4_000_000_000.0
  @roles %{"t" => "queue_t", "u" => "queue_u", "i" => "queue_i"}
  @max_chunk 10
  @max_points 100

  setup do
    # polls only when a test sends :poll
    Application.put_env(:secant_service, :acquisition_poll_interval, 3_600_000)
    on_exit(fn -> Application.delete_env(:secant_service, :acquisition_poll_interval) end)

    node = generate(sec_node())
    store_modules(node)
    node_id = unique_node_id()
    # the services of its session run
    {:ok, _} = Registry.register(Registry.NodeServices, node_id, node.uuid)

    node_db = %{
      node_id: node_id,
      uuid: node.uuid,
      equipment_id: node.equipment_id,
      modules: modules()
    }

    # what the node holds: the current acquisition and its samples so far
    {:ok, fake} =
      Agent.start_link(fn ->
        %{
          acquisition: @t0,
          n: 0,
          complete: false,
          late: 0,
          older: 0,
          fail: [],
          fail_from: nil,
          count: 0,
          older_at: []
        }
      end)

    ctx = %{node: node, node_id: node_id, node_db: node_db, fake: fake}
    start_statem(ctx)
    ctx
  end

  # -- helpers ---------------------------------------------------------------------

  defp modules do
    controller = %{
      name: "queue",
      interface_classes: ["AcquisitionController"],
      custom_properties: %{"acquisition_channels" => @roles},
      commands: [],
      parameters: []
    }

    get_data = %{
      "type" => "matrix",
      "elementtype" => "<f8",
      "names" => ["sample"],
      "maxlen" => [@max_points]
    }

    since = %{
      "type" => "struct",
      "members" => %{
        "acquisition" => %{"type" => "double"},
        "start" => %{"type" => "int"},
        "total" => %{"type" => "int"},
        "complete" => %{"type" => "bool"},
        "data" => %{get_data | "maxlen" => [@max_chunk]}
      }
    }

    channels =
      for {_role, name} <- @roles do
        %{
          name: name,
          interface_classes: ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"],
          custom_properties: %{},
          commands: [
            %{name: "_get_data", argument: nil, result: get_data},
            %{name: "_get_data_since", argument: %{"type" => "int"}, result: since}
          ],
          parameters: []
        }
      end

    [controller | channels]
  end

  # as the finaliser reads them
  defp store_modules(node) do
    for module <- modules() do
      {commands, module} = Map.pop!(module, :commands)

      %{id: id} =
        Ash.create!(
          SecantService.SecNodes.Module,
          module
          |> Map.delete(:parameters)
          |> Map.merge(%{description: "", sec_node_id: node.uuid})
        )

      for command <- commands do
        Ash.create!(
          SecantService.SecNodes.Command,
          Map.merge(command, %{description: "", module_id: id})
        )
      end
    end
  end

  # sample k of each channel: t = k/2, u = k, i = 2k (+ 1000 per later acquisition)
  defp sample("queue_t", k, _offset), do: k / 2
  defp sample("queue_u", k, offset), do: k * 1.0 + offset
  defp sample("queue_i", k, offset), do: 2.0 * k + offset

  defp start_statem(ctx) do
    start_supervised!(
      {FakeNodeStatem,
       {ctx.node_id, %{state: :initialized, active: true, uuid: ctx.node.uuid}, []}}
    )

    FakeNodeStatem.set_reply(ctx.node_id, :do, fn {:do, module, command, value} ->
      reply(ctx.fake, module, command, value)
    end)
  end

  defp reply(fake, module, "_get_data_since", value) do
    asked = String.to_integer(value)

    s =
      Agent.get_and_update(fake, fn s ->
        s = %{s | count: s.count + 1}
        {s, %{s | late: max(s.late - 1, 0), older: max(s.older - 1, 0)}}
      end)

    # `older_at`: the numbers of the requests answered with the previous
    # acquisition; `fail_from`: requests from this index on time out
    s = if s.count in s.older_at, do: %{s | older: 1}, else: s

    if module in s.fail or (s.fail_from != nil and asked >= s.fail_from),
      do: {:error, :timeout},
      else: since_reply(s, module, asked)
  end

  defp reply(_fake, _module, _command, _value), do: {:error, :not_found}

  # `late`: the next reply is a late one, from index 0; `older`: the next
  # reply is a late one of the previous acquisition
  defp since_reply(%{acquisition: id, n: n, complete: complete, late: late} = s, module, asked) do
    id = if s.older > 0, do: id - 1, else: id

    # a late reply to an earlier request: from index 0
    start = if late > 0, do: 0, else: min(asked, n)
    count = min(n - start, @max_chunk)
    offset = (id - @t0) * 1000

    blob =
      for k <- start..(start + count - 1)//1,
          into: <<>>,
          do: <<sample(module, k, offset)::float-little-64>>

    {:done, module, "_get_data_since",
     [
       wire(%{
         "acquisition" => id,
         "start" => start,
         "total" => n,
         "complete" => complete,
         "data" => %{"len" => [count], "blob" => Base.encode64(blob)}
       }),
       %{t: @t0}
     ]}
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
    start_supervised!({SecantService.FakeNodeValues, {ctx.node_id, values}})
  end

  defp node(ctx, changes), do: Agent.update(ctx.fake, &Map.merge(&1, Map.new(changes)))

  defp start_recorder(ctx, id \\ :recorder) do
    pid =
      start_supervised!(
        Supervisor.child_spec({Incremental, ctx.node_db}, id: id, restart: :temporary)
      )

    :sys.get_state(pid)
    pid
  end

  defp status(ctx, pid, code, t, text \\ "status") do
    send_value_update(ctx.node_id, "queue", "status", [[code, text], %{t: t}])
    quiet(pid)
  end

  defp conn_state(ctx, pid, active) do
    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "secop_conn_state",
      {:conn_state, SecantService.Topics.node_address(ctx.node_id), active}
    )

    :sys.get_state(pid)
  end

  # the node's state changes in the client, which reports it
  defp report(ctx, overrides) do
    state =
      Map.merge(%{state: :initialized, active: true, uuid: ctx.node.uuid}, Map.new(overrides))

    FakeNodeStatem.put_state(ctx.node_id, state)

    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "state_change",
      {:state_change, SecantService.Topics.node_address(ctx.node_id), state}
    )
  end

  # the service starts again, and the node connects after that: it sends its
  # values, and is active only then
  defp restart_service(ctx, id) do
    report(ctx, state: :disconnected, active: false)
    pid = start_recorder(ctx, id)
    report(ctx, state: :connected, active: false)
    report(ctx, state: :initialized, active: false)
    pid
  end

  # the session was recorded until the service stopped
  defp recorded_before(ctx) do
    at = DateTime.utc_now()

    SecNodes.record_span!(%{
      id: Ecto.UUID.generate(),
      sec_node_id: ctx.node.uuid,
      started_at: DateTime.add(at, -60),
      alive_until: at,
      ended_at: at,
      end_reason: :stopped
    })
  end

  defp poll(pid) do
    send(pid, :poll)
    quiet(pid)
  end

  defp quiet(pid) do
    eventually(fn ->
      state = :sys.get_state(pid)

      state.poll == nil and RowQueue.rows(state.writes) == [] and
        not state.poll_due?
    end)

    FinaliserJobs.run()
  end

  defp cycles(ctx, pid) do
    quiet(pid)

    AcquisitionCycle
    |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid)
    |> Ash.Query.sort(started_at: :asc)
    |> Ash.Query.load(:channel_roles)
    |> Ash.read!()
  end

  defp values(cycle_id, role) do
    AcquisitionChannelData
    |> Ash.Query.filter(cycle_id == ^cycle_id and role == ^role)
    |> Ash.Query.load([:data])
    |> Ash.read_one!()
    |> then(
      &Decode.to_numbers(&1.elementtype, Decode.decode(&1.encoding, &1.elementtype, &1.data))
    )
  end

  defp chunks(cycle_id),
    do: AcquisitionChannelChunk |> Ash.Query.filter(cycle_id == ^cycle_id) |> Ash.read!()

  # the `start` of each _get_data_since sent to `module`
  defp starts(ctx, module) do
    for {:do, ^module, "_get_data_since", value} <- FakeNodeStatem.requests(ctx.node_id),
        do: String.to_integer(value)
  end

  defp full_gets(ctx),
    do: for({:do, _m, "_get_data", _} <- FakeNodeStatem.requests(ctx.node_id), do: :get)

  defp dt(t), do: DateTime.from_unix!(round(t * 1_000_000), :microsecond)

  # -- tests -------------------------------------------------------------------------

  test "a channel with _get_data_since is detected" do
    [controller | _] = modules = modules()
    channels = SecantService.Acquisition.recordable_channels(controller, modules)

    assert SecantService.Acquisition.incremental?(channels)
    assert Enum.all?(channels, &(&1.since["maxlen"] == [@max_chunk]))
  end

  test "chunks are stored while the cycle runs, and joined at its end", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)

    node(ctx, n: 25)
    poll(pid)

    assert [%{state: :open, sample_count: 25, acquisition: @t0} = cycle] = cycles(ctx, pid)
    # initial poll on BUSY (n=0), then cut at max_chunk: fetched again at once
    assert starts(ctx, "queue_u") == [0, 0, 10, 20]
    assert length(chunks(cycle.id)) == 9

    node(ctx, n: 32)
    poll(pid)
    assert [%{state: :open, sample_count: 32}] = cycles(ctx, pid)
    assert starts(ctx, "queue_u") == [0, 0, 10, 20, 25]

    # the node ends the acquisition; the end is fetched without waiting for a poll
    node(ctx, n: 40, complete: true)
    status(ctx, pid, 100, @t0 + 9, "done")

    assert [%{state: :done, complete: true, truncated: false, sample_count: 40} = done] =
             cycles(ctx, pid)

    assert done.channel_roles == ["i", "t", "u"]
    assert {done.end_status_code, done.end_status_text} == {100, "done"}
    assert values(done.id, "u") == Enum.map(0..39, &(&1 * 1.0))
    assert chunks(done.id) == []
    assert full_gets(ctx) == []

    # times count from the node's start of the acquisition
    assert {:ok, [[t_us, +0.0] | _]} = AcquisitionData.aligned_rows(done.id, ["u"])
    assert t_us == round(@t0 * 1_000_000)
  end

  test "a held cycle keeps being fetched", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)
    status(ctx, pid, 150, @t0 + 2)
    node(ctx, n: 8)
    poll(pid)

    assert [%{state: :open, sample_count: 8}] = cycles(ctx, pid)
  end

  test "prepare during a run ends the cycle once the node says it is complete", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    status(ctx, pid, 340, @t0 + 2)
    status(ctx, pid, 150, @t0 + 3, "prepared")
    assert [%{state: :open}] = cycles(ctx, pid)

    node(ctx, n: 6, complete: true)
    poll(pid)

    assert [%{state: :done, complete: true, sample_count: 6} = cycle] = cycles(ctx, pid)
    assert {cycle.end_status_code, cycle.ended_at} == {150, dt(@t0 + 3)}
  end

  test "a queue reload during a run (PREPARING, same acquisition) keeps the cycle", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    status(ctx, pid, 340, @t0 + 2, "loading queue")
    node(ctx, n: 6)
    status(ctx, pid, 300, @t0 + 3)
    node(ctx, n: 12, complete: true)
    status(ctx, pid, 100, @t0 + 9)

    assert [%{state: :done, complete: true, sample_count: 12, end_status_code: 100}] =
             cycles(ctx, pid)
  end

  @tag :capture_log
  test "a short acquisition after prepare, ended before a poll saw it, gets its own cycle",
       ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    # the poll at PREPARING fails; go starts B, which ends before the next poll
    node(ctx, complete: true, fail: Map.values(@roles))
    status(ctx, pid, 340, @t0 + 2, "preparing")
    status(ctx, pid, 150, @t0 + 3, "prepared")
    node(ctx, acquisition: @t0 + 4, n: 2, complete: true, fail: [])
    status(ctx, pid, 300, @t0 + 4)
    status(ctx, pid, 100, @t0 + 5)
    poll(pid)

    assert [first, second] = cycles(ctx, pid)
    assert %{state: :done, complete: false, sample_count: 5, end_status_code: nil} = first
    assert first.ended_at == dt(@t0 + 4)

    assert %{state: :done, complete: true, sample_count: 2, acquisition: id, end_status_code: 100} =
             second

    assert id == @t0 + 4
  end

  test "complete while still BUSY waits for the status to leave BUSY", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5, complete: true)
    poll(pid)

    assert [%{state: :open}] = cycles(ctx, pid)

    status(ctx, pid, 100, @t0 + 2)
    assert [%{state: :done, complete: true, end_status_code: 100}] = cycles(ctx, pid)
  end

  @tag :capture_log
  test "another acquisition id ends the cycle with what it has, and opens one for the new", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    # another client stopped and started again; the recorder missed the statuses
    node(ctx, acquisition: @t0 + 2, n: 3)
    poll(pid)

    assert [old, new] = cycles(ctx, pid)
    assert %{state: :done, complete: false, sample_count: 5, ended_at: ended} = old
    assert ended == dt(@t0 + 2)
    assert values(old.id, "u") == [0.0, 1.0, 2.0, 3.0, 4.0]

    assert %{state: :open, acquisition: id, sample_count: 3, started_at: started} = new
    assert id == @t0 + 2
    assert started == dt(@t0 + 2)
  end

  @tag :capture_log
  test "a new cycle opening while a poll runs ends the old one with what it has", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    FakeNodeStatem.hold(ctx.node_id, :do)
    asked = length(FakeNodeStatem.requests(ctx.node_id))
    send(pid, :poll)
    eventually(fn -> length(FakeNodeStatem.requests(ctx.node_id)) > asked end)

    # stop and go by another client while the poll waits for its reply
    send_value_update(ctx.node_id, "queue", "status", [[100, "stopped"], %{t: @t0 + 2}])
    send_value_update(ctx.node_id, "queue", "status", [[300, "busy"], %{t: @t0 + 3}])
    :sys.get_state(pid)
    node(ctx, acquisition: @t0 + 3, n: 2)
    FakeNodeStatem.release(ctx.node_id, :do)
    quiet(pid)
    poll(pid)

    assert [old, new] = cycles(ctx, pid)
    assert %{state: :done, complete: false, sample_count: 5, end_status_code: 100} = old
    assert %{state: :open, acquisition: id, sample_count: 2} = new
    assert id == @t0 + 3
  end

  test "a late reply is ignored", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 15)
    poll(pid)

    node(ctx, n: 18, late: 1, complete: true)
    status(ctx, pid, 100, @t0 + 2)

    assert [%{state: :done, complete: true} = cycle] = cycles(ctx, pid)
    assert values(cycle.id, "t") == Enum.map(0..17, &(&1 / 2))
    # the late reply (start 0) was not taken: index 15 was asked again
    assert starts(ctx, "queue_t") == [0, 0, 10, 15, 15]
  end

  test "a late reply of the previous acquisition is ignored", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    node(ctx, n: 8, older: 1)
    poll(pid)

    assert [%{state: :open, acquisition: @t0, sample_count: 8}] = cycles(ctx, pid)
  end

  @tag :capture_log
  test "a short run that ends before any poll reply leaves no empty row; the next go opens cleanly",
       ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)

    # first run starts and ends while requests are blocked; no reply ever arrives for it
    FakeNodeStatem.hold(ctx.node_id, :do)
    send_value_update(ctx.node_id, "queue", "status", [[300, "busy"], %{t: @t0 + 1}])
    eventually(fn -> FakeNodeStatem.requests(ctx.node_id) != [] end)
    send_value_update(ctx.node_id, "queue", "status", [[100, "done"], %{t: @t0 + 2}])

    # meanwhile another client starts the next acquisition
    send_value_update(ctx.node_id, "queue", "status", [[300, "busy"], %{t: @t0 + 3}])
    :sys.get_state(pid)
    node(ctx, acquisition: @t0 + 3, n: 2)
    FakeNodeStatem.release(ctx.node_id, :do)
    quiet(pid)
    poll(pid)

    assert [%{state: :open, acquisition: id, sample_count: 2}] = cycles(ctx, pid)
    assert id == @t0 + 3
  end

  @tag :capture_log
  test "after a restart a cycle without a stored id keeps to its chunks' acquisition", ctx do
    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: ctx.node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        state: :open
      })

    for {role, module} <- @roles do
      blob = for k <- 0..4, into: <<>>, do: <<sample(module, k, 0)::float-little-64>>

      SecNodes.store_acquisition_chunk!(%{
        cycle_id: cycle.id,
        role: role,
        acquisition: @t0,
        start: 0,
        count: 5,
        elementtype: "<f8",
        len: [5],
        data: blob
      })
    end

    # the node started another acquisition while the recorder was down
    node(ctx, acquisition: @t0 + 1, n: 8)
    pid = start_recorder(ctx)
    poll(pid)

    assert [old, new] = cycles(ctx, pid)
    assert %{id: id, state: :done, complete: false, sample_count: 5} = old
    assert id == cycle.id
    assert values(old.id, "u") == [0.0, 1.0, 2.0, 3.0, 4.0]
    assert %{state: :open, acquisition: new_id} = new
    assert new_id == @t0 + 1
  end

  test "an open row without an id and samples ends, and the next acquisition is recorded", ctx do
    left =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: ctx.node.uuid,
        controller: "queue",
        started_at: dt(@t0 - 10),
        state: :open
      })

    recorded_before(ctx)
    node(ctx, n: 4)
    pid = start_recorder(ctx)
    poll(pid)

    assert [
             %{state: :done, complete: false, sample_count: nil} = old,
             %{state: :open, acquisition: @t0, sample_count: 4}
           ] = cycles(ctx, pid)

    assert old.id == left.id
    assert old.ended_at == old.started_at
  end

  @tag :capture_log
  test "a row without an id is not taken for empty when its chunks can't be read", ctx do
    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: ctx.node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        state: :open
      })

    SecNodes.store_acquisition_chunk!(%{
      cycle_id: cycle.id,
      role: "u",
      acquisition: @t0,
      start: 0,
      count: 1,
      elementtype: "<f8",
      len: [1],
      data: <<0.0::float-little-64>>
    })

    Application.put_env(:secant_service, :acquisition_settle_retry, 50)
    on_exit(fn -> Application.delete_env(:secant_service, :acquisition_settle_retry) end)

    # reading chunks fails as without a connection
    for sql <- [
          "ALTER TABLE acquisition_channel_chunks RENAME TO chunks_away",
          "CREATE FUNCTION no_chunks() RETURNS SETOF chunks_away LANGUAGE plpgsql AS " <>
            "$$ BEGIN RAISE EXCEPTION 'DBConnection.ConnectionError'; END $$",
          "CREATE VIEW acquisition_channel_chunks AS SELECT * FROM no_chunks()"
        ],
        do: Repo.query!(sql)

    pid = start_recorder(ctx)
    assert %{started?: false} = state = :sys.get_state(pid)
    assert RowQueue.rows(state.writes) == []

    Repo.query!("DROP VIEW acquisition_channel_chunks")
    Repo.query!("ALTER TABLE chunks_away RENAME TO acquisition_channel_chunks")

    eventually(fn -> match?(%{active: %{acquisition: @t0}}, :sys.get_state(pid)) end)
    assert [%{state: :open}] = Ash.read!(AcquisitionCycle)
  end

  test "a stale cycle without a stored id is finalised with its chunks' acquisition", ctx do
    old =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: ctx.node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        ended_at: dt(@t0 + 4),
        state: :pending
      })

    for {role, module} <- @roles do
      blob = for k <- 0..2, into: <<>>, do: <<sample(module, k, 0)::float-little-64>>

      SecNodes.store_acquisition_chunk!(%{
        cycle_id: old.id,
        role: role,
        acquisition: @t0,
        start: 0,
        count: 3,
        elementtype: "<f8",
        len: [3],
        data: blob
      })
    end

    SecNodes.record_acquisition_cycle!(%{
      id: Ecto.UUID.generate(),
      sec_node_id: ctx.node.uuid,
      controller: "queue",
      started_at: dt(@t0 + 5),
      state: :open
    })

    pid = start_recorder(ctx)

    assert [%{state: :done, sample_count: 3, acquisition: id} | _] = cycles(ctx, pid)
    assert id == @t0
  end

  @tag :capture_log
  test "a node that restarted (acquisition 0) ends the cycle without opening another", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    node(ctx, acquisition: 0.0, n: 0, complete: true)
    poll(pid)

    assert [%{state: :done, complete: false, sample_count: 5}] = cycles(ctx, pid)
  end

  test "an acquisition without samples is complete with empty channels", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 0, complete: true)
    status(ctx, pid, 100, @t0 + 2)

    assert [%{state: :done, complete: true, sample_count: 0, channel_roles: ["i", "t", "u"]}] =
             cycles(ctx, pid)
  end

  @tag :capture_log
  test "a cycle ended early keeps every channel's samples and is read up to its shortest", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    node(ctx, n: 8, fail: ["queue_i"])
    poll(pid)
    node(ctx, acquisition: @t0 + 2, n: 1, fail: [])
    poll(pid)

    assert [old, _new] = cycles(ctx, pid)
    assert %{state: :done, complete: false, sample_count: 8} = old
    assert {:ok, rows} = AcquisitionData.aligned_rows(old.id, ["u", "i"])
    assert length(rows) == 5
    assert {:ok, rows} = AcquisitionData.aligned_rows(old.id, ["u"])
    assert length(rows) == 8
  end

  test "a lagging channel catching up is announced though the sample count stays", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 8, fail: ["queue_i"])
    poll(pid)
    assert [%{id: id, state: :open, sample_count: 8}] = cycles(ctx, pid)

    Phoenix.PubSub.subscribe(
      SecantService.PubSub,
      SecantService.Topics.acquisition_cycles(ctx.node.uuid)
    )

    node(ctx, fail: [])
    poll(pid)

    assert_receive {:acquisition_cycle, _uuid, ^id}
    assert {:ok, rows} = AcquisitionData.aligned_rows(id, ["u", "i"])
    assert length(rows) == 8
  end

  test "a channel that gave its last sample stays done when a later poll fails", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 4, complete: true, fail: ["queue_i"])
    status(ctx, pid, 100, @t0 + 2)

    node(ctx, fail: ["queue_t"])
    poll(pid)

    assert [%{state: :done, complete: true, sample_count: 4}] = cycles(ctx, pid)
  end

  @tag :capture_log
  test "after a reconnect a node's ids may start lower (clock set back)", ctx do
    pid = start_recorder(ctx)
    node(ctx, acquisition: @t0 + 50)
    status(ctx, pid, 100, @t0 + 49)
    status(ctx, pid, 300, @t0 + 50)
    node(ctx, n: 3, complete: true)
    status(ctx, pid, 100, @t0 + 60)

    # the node restarts with its clock set back, then runs another acquisition
    conn_state(ctx, pid, false)
    node(ctx, acquisition: @t0 + 10, n: 0, complete: false)
    conn_state(ctx, pid, true)
    status(ctx, pid, 300, @t0 + 11)
    node(ctx, n: 4)
    poll(pid)

    # sorted by start: the second acquisition started earlier on the node's clock
    assert [%{state: :open, acquisition: id, sample_count: 4}, %{state: :done, complete: true}] =
             cycles(ctx, pid)

    assert id == @t0 + 10
  end

  @tag :capture_log
  test "a node restarted mid-run with its clock set back: the next acquisition is recorded",
       ctx do
    pid = start_recorder(ctx)
    node(ctx, acquisition: @t0 + 50)
    status(ctx, pid, 100, @t0 + 49)
    status(ctx, pid, 300, @t0 + 50)
    node(ctx, n: 3)
    poll(pid)

    conn_state(ctx, pid, false)
    conn_state(ctx, pid, true)
    node(ctx, acquisition: 0.0, n: 0, complete: true)
    status(ctx, pid, 100, @t0 + 5)

    node(ctx, acquisition: @t0 + 10, n: 4, complete: false)
    status(ctx, pid, 300, @t0 + 11)
    poll(pid)

    assert [%{state: :open, acquisition: id, sample_count: 4}, %{state: :done, complete: false}] =
             cycles(ctx, pid)

    assert id == @t0 + 10
  end

  @tag :capture_log
  test "a node restarted mid-run and BUSY again with a lower id ends the open cycle", ctx do
    pid = start_recorder(ctx)
    node(ctx, acquisition: @t0 + 50)
    status(ctx, pid, 100, @t0 + 49)
    status(ctx, pid, 300, @t0 + 50)
    node(ctx, n: 3)
    poll(pid)

    # back before the recorder saw any other status
    conn_state(ctx, pid, false)
    node(ctx, acquisition: @t0 + 10, n: 4, complete: false)
    conn_state(ctx, pid, true)
    poll(pid)

    assert [%{state: :open, acquisition: id, sample_count: 4}, %{state: :done, sample_count: 3}] =
             cycles(ctx, pid)

    assert id == @t0 + 10
  end

  @tag :capture_log
  test "an unfinished cycle's id read at start doesn't refuse a restarted node's later ids",
       ctx do
    SecNodes.record_acquisition_cycle!(%{
      id: Ecto.UUID.generate(),
      sec_node_id: ctx.node.uuid,
      controller: "queue",
      started_at: dt(@t0 + 50),
      acquisition: @t0 + 50,
      state: :open
    })

    # while the service was down, the node restarted with its clock set back
    node(ctx, acquisition: @t0 + 10, n: 4, complete: true)
    pid = start_recorder(ctx)
    poll(pid)
    status(ctx, pid, 100, @t0 + 12)

    node(ctx, acquisition: @t0 + 20, n: 3, complete: false)
    status(ctx, pid, 300, @t0 + 20)
    poll(pid)

    assert Enum.any?(cycles(ctx, pid), &match?(%{state: :open, sample_count: 3}, &1))
  end

  @tag :capture_log
  test "a stored cycle's id doesn't refuse a restarted node's lower id at start", ctx do
    SecNodes.record_acquisition_cycle!(%{
      id: Ecto.UUID.generate(),
      sec_node_id: ctx.node.uuid,
      controller: "queue",
      started_at: dt(@t0 + 50),
      ended_at: dt(@t0 + 60),
      acquisition: @t0 + 50,
      state: :pending
    })

    # the node restarted with its clock set back and is BUSY with C
    node(ctx, acquisition: @t0 + 10, n: 4)
    start_values(ctx, 300, @t0 + 11)
    pid = start_recorder(ctx)
    poll(pid)

    assert [%{state: :open, acquisition: id, sample_count: 4}, %{state: :done}] =
             cycles(ctx, pid)

    assert id == @t0 + 10
  end

  @tag :capture_log
  test "a cycle the node ended is closed when a channel keeps failing", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    node(ctx, complete: true, fail: ["queue_i"])
    status(ctx, pid, 340, @t0 + 2, "preparing")
    status(ctx, pid, 150, @t0 + 3, "prepared")
    for _ <- 1..3, do: poll(pid)

    assert [%{state: :done, complete: false, end_status_code: 340}] = cycles(ctx, pid)
  end

  @tag :capture_log
  test "when every poll fails during a run, the next acquisition still opens cleanly", ctx do
    pid = start_recorder(ctx)
    node(ctx, fail: Map.values(@roles))
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    status(ctx, pid, 340, @t0 + 2, "preparing")
    status(ctx, pid, 150, @t0 + 3, "prepared")
    # go: once the node answers again, B opens cleanly with no empty placeholder row for A
    node(ctx, acquisition: @t0 + 4, n: 2, fail: [])
    status(ctx, pid, 300, @t0 + 4)
    poll(pid)

    assert [%{state: :open, sample_count: 2, acquisition: id, started_at: started}] =
             cycles(ctx, pid)

    assert id == @t0 + 4
    assert started == dt(@t0 + 4)
  end

  @tag :capture_log
  test "a cycle opened from an ended one doesn't end before its start", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)
    status(ctx, pid, 100, @t0 + 2)

    node(ctx, acquisition: @t0 + 10, n: 3, complete: true)
    poll(pid)

    assert [_first, %{state: :done, complete: true, sample_count: 3} = second] =
             cycles(ctx, pid)

    assert second.ended_at == dt(@t0 + 10)
  end

  @tag :capture_log
  test "a channel failing after its first chunk still confirms the cycle's id", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0 + 9)
    node(ctx, acquisition: @t0 + 10, n: 15, fail_from: 10, count: 0, older_at: [3])
    status(ctx, pid, 300, @t0 + 11)
    # the first channel takes the id, then fails; the second gets a late reply
    poll(pid)

    assert [%{state: :open, acquisition: id}] = cycles(ctx, pid)
    assert id == @t0 + 10
  end

  test "at start the open cycle is the latest, even when it started earlier", ctx do
    SecNodes.record_acquisition_cycle!(%{
      id: Ecto.UUID.generate(),
      sec_node_id: ctx.node.uuid,
      controller: "queue",
      started_at: dt(@t0 + 50),
      ended_at: dt(@t0 + 60),
      acquisition: @t0 + 50,
      state: :pending
    })

    # the node's clock stepped back before this cycle opened
    open =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: ctx.node.uuid,
        controller: "queue",
        started_at: dt(@t0 + 10),
        acquisition: @t0 + 10,
        state: :open
      })

    node(ctx, acquisition: @t0 + 10, n: 4)
    start_values(ctx, 300, @t0 + 11)
    pid = start_recorder(ctx)
    poll(pid)

    assert [%{id: id, state: :open, sample_count: 4}, %{state: :done}] = cycles(ctx, pid)
    assert id == open.id
  end

  @tag :capture_log
  test "an id not newer than a confirmed one never gets a cycle of its own", ctx do
    pid = start_recorder(ctx)
    node(ctx, acquisition: @t0 + 50)
    status(ctx, pid, 100, @t0 + 49)
    status(ctx, pid, 300, @t0 + 50)
    node(ctx, n: 3, complete: true)
    status(ctx, pid, 100, @t0 + 55)

    # the clock stepped back; B's first reply is a late one of A
    node(ctx, acquisition: @t0 + 51, n: 2, complete: false, count: 0, older_at: [1])
    status(ctx, pid, 300, @t0 + 45)
    poll(pid)
    poll(pid)

    assert [%{acquisition: a}] = Enum.filter(cycles(ctx, pid), &(&1.acquisition == @t0 + 50))
    assert a == @t0 + 50
  end

  @tag :capture_log
  test "acquisition 0 ends a cycle without an id, and later lower ids are recorded", ctx do
    pid = start_recorder(ctx)
    node(ctx, acquisition: @t0 + 50)
    status(ctx, pid, 100, @t0 + 49)
    status(ctx, pid, 300, @t0 + 50)
    node(ctx, n: 3, complete: true)
    status(ctx, pid, 100, @t0 + 55)

    # BUSY again, then the node restarts without the connection dropping
    status(ctx, pid, 300, @t0 + 60)
    node(ctx, acquisition: 0.0, n: 0, complete: true)
    poll(pid)

    status(ctx, pid, 100, @t0 + 5)
    node(ctx, acquisition: @t0 + 10, n: 4, complete: false)
    status(ctx, pid, 300, @t0 + 11)
    poll(pid)

    assert Enum.any?(
             cycles(ctx, pid),
             &match?(%{state: :open, sample_count: 4, acquisition: a} when a == @t0 + 10, &1)
           )
  end

  @tag :capture_log
  test "a short acquisition after an unreachable run is still recorded once polling recovers",
       ctx do
    pid = start_recorder(ctx)
    node(ctx, fail: Map.values(@roles))
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    poll(pid)

    status(ctx, pid, 340, @t0 + 2, "preparing")
    status(ctx, pid, 150, @t0 + 3, "prepared")
    node(ctx, acquisition: @t0 + 4, n: 2, complete: true)
    status(ctx, pid, 300, @t0 + 4)
    status(ctx, pid, 100, @t0 + 5)
    node(ctx, fail: [])
    poll(pid)

    assert [%{state: :done, complete: true, sample_count: 2, acquisition: id, ended_at: ended}] =
             cycles(ctx, pid)

    assert id == @t0 + 4
    assert ended == dt(@t0 + 5)
  end

  test "the fake's replies are what the client's parser hands over" do
    node_id = {~c"wire-check", 1}
    {:ok, _} = Registry.register(SecantClient.Registry.NodeStatem, node_id, nil)

    reply = %{
      "acquisition" => @t0,
      "start" => 0,
      "total" => 2,
      "complete" => true,
      "data" => %{
        "len" => [2],
        "blob" => Base.encode64(<<0.0::float-little-64, 0.5::float-little-64>>)
      }
    }

    line = "done queue_t:_get_data_since " <> Jason.encode!([reply, %{"t" => @t0}])
    SecantClient.Parser.parse(node_id, line)

    assert_receive {:done, "queue_t", "_get_data_since", [value | _]}
    assert value == wire(reply)
    assert Decode.string_keys(value) == reply
  end

  @tag :capture_log
  test "after id 0 ended a cycle, the next BUSY opens one without another status between",
       ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 3)
    poll(pid)

    node(ctx, acquisition: 0.0, n: 0, complete: true)
    poll(pid)

    node(ctx, acquisition: @t0 + 5, n: 2, complete: false)
    status(ctx, pid, 300, @t0 + 5)
    poll(pid)

    assert [%{state: :done}, %{state: :open, sample_count: 2, acquisition: id}] =
             cycles(ctx, pid)

    assert id == @t0 + 5
  end

  @tag :capture_log
  test "id 0 doesn't end a running cycle without an id", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    node(ctx, acquisition: 0.0, n: 0, complete: true)
    status(ctx, pid, 300, @t0 + 2)
    poll(pid)

    node(ctx, acquisition: @t0 + 1, n: 4, complete: false)
    poll(pid)

    assert [%{state: :open, sample_count: 4, acquisition: id}] = cycles(ctx, pid)
    assert id == @t0 + 1
  end

  test "a status from before a reconnect doesn't end a cycle the node completed meanwhile",
       ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 3)
    poll(pid)
    status(ctx, pid, 151, @t0 + 2, "held")

    # resumed and finished while disconnected; polled before the statuses are resent
    conn_state(ctx, pid, false)
    conn_state(ctx, pid, true)
    node(ctx, n: 6, complete: true)
    poll(pid)
    assert [%{state: :open}] = cycles(ctx, pid)

    status(ctx, pid, 100, @t0 + 9)

    assert [%{state: :done, complete: true, end_status_code: 100} = cycle] = cycles(ctx, pid)
    assert cycle.ended_at == dt(@t0 + 9)
  end

  test "a cycle continued after a restart, its id confirmed, is not a catch-up", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 3)
    poll(pid)
    stop_supervised!(:recorder)

    pid = start_recorder(ctx, :again)
    node(ctx, n: 5, complete: true)
    poll(pid)
    status(ctx, pid, 100, @t0 + 5)

    assert [%{state: :done, complete: true, catch_up: false}] = cycles(ctx, pid)
  end

  test "a cycle that had every sample stays complete when a newer id ends it", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5, complete: true)
    poll(pid)

    # the status leaving BUSY was missed
    node(ctx, acquisition: @t0 + 2, n: 1, complete: false)
    poll(pid)

    assert [%{state: :done, complete: true, sample_count: 5}, %{state: :open}] = cycles(ctx, pid)
  end

  test "PREPARING during a run fetches the end at once", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5)
    poll(pid)

    node(ctx, n: 7, complete: true)
    status(ctx, pid, 340, @t0 + 2, "preparing")

    assert [%{state: :done, complete: true, sample_count: 7, end_status_code: 340}] =
             cycles(ctx, pid)
  end

  test "a controller with one channel without _get_data_since is fetched at the end" do
    [controller, first | rest] = modules()
    plain = %{first | interface_classes: ["AcquisitionChannel", "Readable"]}

    channels =
      SecantService.Acquisition.recordable_channels(controller, [controller, plain | rest])

    assert length(channels) == 3
    refute SecantService.Acquisition.incremental?(channels)
  end

  test "a full buffer ends the cycle truncated", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)

    node(ctx, n: @max_points, complete: true)
    status(ctx, pid, 400, @t0 + 2, "BufferFullError: buffer full after 100 samples")

    assert [%{state: :done, complete: true, truncated: true, sample_count: @max_points}] =
             cycles(ctx, pid)
  end

  test "after a restart the cycle continues from the stored index", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 25)
    poll(pid)
    [%{id: id}] = cycles(ctx, pid)
    stop_supervised!(:recorder)
    recorded_before(ctx)

    # the services start before the node is connected
    pid = restart_service(ctx, :again)
    assert [%{id: ^id, state: :open, sample_count: 25}] = cycles(ctx, pid)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 27)
    conn_state(ctx, pid, true)
    poll(pid)

    assert [%{id: ^id, state: :open, sample_count: 27}] = cycles(ctx, pid)
    # initial poll on BUSY (n=0), then 0, 10, 20, and after restart continues from 25
    assert starts(ctx, "queue_u") == [0, 0, 10, 20, 25]
  end

  @tag :capture_log
  test "an acquisition that ran around a restart is stored once", ctx do
    # it began just before the service stopped, and has ended since
    recorded_before(ctx)
    node(ctx, n: 4, complete: true, fail: Map.values(@roles))

    pid = restart_service(ctx, :recorder)
    status(ctx, pid, 100, @t0 + 5)
    assert starts(ctx, "queue_u") == []

    # the first request fails
    conn_state(ctx, pid, true)
    assert cycles(ctx, pid) == []
    assert starts(ctx, "queue_u") == [0]

    node(ctx, fail: [])
    poll(pid)

    assert [%{id: id, state: :done, complete: true, sample_count: 4} = cycle] = cycles(ctx, pid)
    assert cycle.acquisition == @t0
    assert cycle.ended_at == dt(@t0 + 5)
    poll(pid)
    asked = length(starts(ctx, "queue_t"))

    # another restart: the node still holds it, and it is known by its id
    stop_supervised!(:recorder)
    pid = restart_service(ctx, :again)
    status(ctx, pid, 100, @t0 + 5)
    conn_state(ctx, pid, true)
    quiet(pid)
    poll(pid)

    assert [%{id: ^id}] = cycles(ctx, pid)
    assert length(starts(ctx, "queue_t")) == asked + 1
  end

  test "a new session does not take an acquisition from before it", ctx do
    node(ctx, n: 4, complete: true)
    pid = restart_service(ctx, :recorder)
    status(ctx, pid, 100, @t0 + 5)
    conn_state(ctx, pid, true)
    poll(pid)

    assert cycles(ctx, pid) == []
    assert starts(ctx, "queue_u") == []
  end

  # a cycle with every sample, stored but not joined when the service stopped
  defp left_complete(ctx) do
    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: ctx.node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        ended_at: dt(@t0 + 3),
        acquisition: @t0,
        state: :pending,
        complete: true
      })

    for {role, name} <- @roles do
      SecNodes.store_acquisition_chunk!(%{
        cycle_id: cycle.id,
        role: role,
        acquisition: @t0,
        start: 0,
        count: 3,
        elementtype: "<f8",
        len: [3],
        data: for(k <- 0..2, into: <<>>, do: <<sample(name, k, 0)::float-little-64>>)
      })
    end

    cycle
  end

  test "a complete cycle that waited to be joined stays complete with the node off", ctx do
    %{id: id} = left_complete(ctx)
    report(ctx, state: :disconnected, active: false)
    pid = start_recorder(ctx)

    assert [%{id: ^id, state: :done, complete: true, sample_count: 3}] = cycles(ctx, pid)
    assert values(id, "u") == [0.0, 1.0, 2.0]
    assert chunks(id) == []
    assert starts(ctx, "queue_u") == []
  end

  test "a complete cycle that waited to be joined stays complete with the next one running",
       ctx do
    %{id: id} = left_complete(ctx)
    node(ctx, acquisition: @t0 + 10, n: 2)
    start_values(ctx, 300, @t0 + 10)
    pid = start_recorder(ctx)

    assert [%{id: ^id, state: :done, complete: true, sample_count: 3}, next] = cycles(ctx, pid)
    assert %{state: :open, sample_count: 2} = next
    assert next.acquisition == @t0 + 10
  end

  test "a status of the node's next session is ignored, also from before the start", ctx do
    node(ctx, n: 4)
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)

    # the description changed while these services still run
    report(ctx, uuid: Ecto.UUID.generate())
    status(ctx, pid, 300, @t0 + 1)
    poll(pid)
    assert cycles(ctx, pid) == []

    stop_supervised!(:recorder)
    start_values(ctx, 300, @t0 + 1)
    pid = start_recorder(ctx, :again)
    status(ctx, pid, 100, @t0 + 2)
    status(ctx, pid, 300, @t0 + 3)
    poll(pid)

    assert cycles(ctx, pid) == []
    assert starts(ctx, "queue_u") == []
  end

  test "an ended cycle whose channel never answers is finalised without it", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 4)
    poll(pid)

    FakeNodeStatem.set_reply(ctx.node_id, :do, fn
      {:do, "queue_i", _command, _value} -> {:error, :timeout}
      {:do, module, command, value} -> reply(ctx.fake, module, command, value)
    end)

    node(ctx, complete: true)
    status(ctx, pid, 100, @t0 + 2)
    poll(pid)
    poll(pid)

    assert [%{state: :done, complete: false, sample_count: 4} = cycle] = cycles(ctx, pid)
    # the samples fetched while it ran are kept
    assert cycle.channel_roles == ["i", "t", "u"]
    assert SecNodes.acquisition_chunks!(cycle.id) == []
  end

  test "on a stop, a cycle that has ended is handed over once its row is written", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 4, complete: true)
    poll(pid)
    assert [%{id: id, state: :open}] = cycles(ctx, pid)

    CycleOutage.fail_writes(2)
    send_value_update(ctx.node_id, "queue", "status", [[100, "done"], %{t: @t0 + 2}])
    eventually(fn -> :sys.get_state(pid).writes.paused? end)
    assert FinaliserJobs.waiting() == []

    GenServer.stop(pid)
    assert FinaliserJobs.waiting() == [id]
    assert %{state: :pending, complete: true} = SecNodes.get_acquisition_cycle!(id)
  end

  test "a slow finalisation does not block polling of the next acquisition", ctx do
    test_pid = self()

    Application.put_env(:secant_service, :acquisition_store_channel, fn row ->
      send(test_pid, {:storing, row.cycle_id, self()})
      receive do: (:go_on -> :ok)
      SecNodes.store_acquisition_channel_data(row)
    end)

    on_exit(fn -> Application.delete_env(:secant_service, :acquisition_store_channel) end)

    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 5, complete: true)
    send_value_update(ctx.node_id, "queue", "status", [[100, "done"], %{t: @t0 + 2}])
    eventually(fn -> FinaliserJobs.waiting() != [] end)
    job = Task.async(&FinaliserJobs.run/0)

    # Finaliser is now blocked storing the first channel of cycle A
    assert_receive {:storing, cycle_a_id, finaliser_task}, 5_000

    # Meanwhile, acquisition B starts on the same controller and is polled immediately!
    node(ctx, acquisition: @t0 + 10, n: 4, complete: false)
    send_value_update(ctx.node_id, "queue", "status", [[300, "busy"], %{t: @t0 + 10}])

    eventually(fn ->
      state = :sys.get_state(pid)

      match?(%{acquisition: id, sample_count: 4} when id == @t0 + 10, state.active) and
        state.poll == nil and RowQueue.rows(state.writes) == []
    end)

    # Cycle A is still :pending while B is already :open with 4 samples stored
    in_db =
      AcquisitionCycle
      |> Ash.Query.filter(sec_node_id == ^ctx.node.uuid)
      |> Ash.Query.sort(started_at: :asc)
      |> Ash.read!()

    assert [%{id: ^cycle_a_id, state: :pending}, %{state: :open, sample_count: 4}] = in_db

    # Unblock Finaliser for all 3 channels of cycle A
    send(finaliser_task, :go_on)

    for _ <- 1..2 do
      assert_receive {:storing, ^cycle_a_id, ^finaliser_task}, 5_000
      send(finaliser_task, :go_on)
    end

    Task.await(job)

    assert [
             %{id: ^cycle_a_id, state: :done, complete: true, sample_count: 5},
             %{state: :open, sample_count: 4}
           ] = cycles(ctx, pid)
  end

  test "an already-recorded acquisition returned after reconnect or restart is not duplicated",
       ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    status(ctx, pid, 300, @t0 + 1)
    node(ctx, n: 4, complete: true)
    status(ctx, pid, 100, @t0 + 2)

    assert [%{state: :done, complete: true, acquisition: @t0}] = cycles(ctx, pid)

    # Reconnect while node still serves the finished acquisition @t0
    conn_state(ctx, pid, false)
    conn_state(ctx, pid, true)
    poll(pid)
    status(ctx, pid, 340, @t0 + 3, "preparing")
    status(ctx, pid, 150, @t0 + 4, "prepared")
    poll(pid)

    assert [%{state: :done, complete: true, acquisition: @t0}] = cycles(ctx, pid)

    # Restart recorder in the same session while node still serves @t0
    stop_supervised!(:recorder)
    pid = start_recorder(ctx, :again)
    poll(pid)

    assert [%{state: :done, complete: true, acquisition: @t0}] = cycles(ctx, pid)
  end

  test "an acquisition id ahead of the node's status clock does not split the cycle", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0 + 50)
    # Node's clock stepped back while its id stayed ahead (MIN_ID_STEP)
    node(ctx, acquisition: @t0 + 51, n: 4, complete: false)
    status(ctx, pid, 300, @t0 + 10)
    node(ctx, n: 6, complete: true)
    status(ctx, pid, 100, @t0 + 12)

    assert [%{state: :done, complete: true, sample_count: 6, acquisition: id}] = cycles(ctx, pid)
    assert id == @t0 + 51
  end

  test "an idle controller does not poll on timer ticks while IDLE", ctx do
    pid = start_recorder(ctx)
    status(ctx, pid, 100, @t0)
    before = length(FakeNodeStatem.requests(ctx.node_id))

    poll(pid)
    poll(pid)

    assert length(FakeNodeStatem.requests(ctx.node_id)) == before
  end
end
