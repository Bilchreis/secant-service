defmodule SecantService.AcquisitionRecorderFinaliserTest do
  use SecantService.DataCase, async: false

  import SecantService.NodeFixtures, only: [eventually: 1]

  require Ash.Query

  alias SecantService.AcquisitionData
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.{Common, Finaliser}
  alias SecantService.SecNodes
  alias SecantService.SecNodes.{AcquisitionChannelChunk, AcquisitionChannelData, AcquisitionCycle}
  alias SecantService.Topics

  @t0 4_000_000_000.0
  @roles %{"t" => "queue_t", "u" => "queue_u"}

  defp dt(t), do: DateTime.from_unix!(round(t * 1_000_000), :microsecond)

  defp node_with_incremental_controller do
    node = generate(sec_node())

    get_data = %{
      "type" => "matrix",
      "elementtype" => "<f8",
      "names" => ["sample"],
      "maxlen" => [100]
    }

    since = %{
      "type" => "struct",
      "members" => %{
        "acquisition" => %{"type" => "double"},
        "start" => %{"type" => "int"},
        "total" => %{"type" => "int"},
        "complete" => %{"type" => "bool"},
        "data" => %{get_data | "maxlen" => [10]}
      }
    }

    controller =
      Ash.create!(
        SecantService.SecNodes.Module,
        %{
          name: "queue",
          description: "controller",
          interface_classes: ["AcquisitionController"],
          custom_properties: %{"acquisition_channels" => @roles},
          sec_node_id: node.uuid
        }
      )

    for {_role, name} <- @roles do
      mod =
        Ash.create!(
          SecantService.SecNodes.Module,
          %{
            name: name,
            description: "channel",
            interface_classes: ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"],
            custom_properties: %{},
            sec_node_id: node.uuid
          }
        )

      Ash.create!(SecantService.SecNodes.Command, %{
        name: "_get_data",
        description: "all",
        argument: nil,
        result: get_data,
        module_id: mod.id
      })

      Ash.create!(SecantService.SecNodes.Command, %{
        name: "_get_data_since",
        description: "since",
        argument: %{"type" => "int"},
        result: since,
        module_id: mod.id
      })
    end

    _ = controller
    node
  end

  defp store_chunks(cycle_id, count, acq \\ @t0) do
    for {role, _name} <- @roles do
      SecNodes.store_acquisition_chunk!(%{
        cycle_id: cycle_id,
        role: role,
        acquisition: acq,
        start: 0,
        count: count,
        elementtype: "<f8",
        len: [count],
        data: chunk_blob(role, count)
      })
    end
  end

  defp chunk_blob(role, count) do
    for k <- 0..(count - 1)//1, into: <<>> do
      val = if role == "t", do: k / 2, else: k * 10.0
      <<val::float-little-64>>
    end
  end

  defp cycle_by_id(id) do
    AcquisitionCycle
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.load(:channel_roles)
    |> Ash.read_one!()
  end

  defp chunks(cycle_id) do
    AcquisitionChannelChunk |> Ash.Query.filter(cycle_id == ^cycle_id) |> Ash.read!()
  end

  defp channel_values(cycle_id, role) do
    AcquisitionChannelData
    |> Ash.Query.filter(cycle_id == ^cycle_id and role == ^role)
    |> Ash.Query.load([:data])
    |> Ash.read_one!()
    |> then(
      &Decode.to_numbers(&1.elementtype, Decode.decode(&1.encoding, &1.elementtype, &1.data))
    )
  end

  # only the cycles of sessions that are over are orphaned
  defp archived(node), do: SecNodes.archive_sec_node!(node)

  test "sweep finalises orphaned open cycles from archived sessions" do
    node = node_with_incremental_controller() |> archived()
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.acquisition_cycles(node.uuid))

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        acquisition: @t0,
        state: :open
      })

    store_chunks(cycle.id, 4)

    queued = Finaliser.sweep()
    assert cycle.id in queued

    eventually(fn -> Finaliser.idle?() end)

    done = cycle_by_id(cycle.id)
    assert %{state: :done, complete: false, sample_count: 4, channel_roles: ["t", "u"]} = done
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0, 30.0]
    assert chunks(cycle.id) == []
    assert {:ok, rows} = AcquisitionData.aligned_rows(cycle.id, ["u"])
    assert length(rows) == 4

    uuid = node.uuid
    cycle_id = cycle.id
    assert_receive {:acquisition_cycle, ^uuid, ^cycle_id}
  end

  test "a channel with fewer samples does not cut the others" do
    node = node_with_incremental_controller() |> archived()

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        acquisition: @t0,
        state: :open
      })

    # "u" gets a sample only for some records, here for none
    SecNodes.store_acquisition_chunk!(%{
      cycle_id: cycle.id,
      role: "t",
      acquisition: @t0,
      start: 0,
      count: 4,
      elementtype: "<f8",
      len: [4],
      data: chunk_blob("t", 4)
    })

    SecNodes.store_acquisition_chunk!(%{
      cycle_id: cycle.id,
      role: "u",
      acquisition: @t0,
      start: 0,
      count: 0,
      elementtype: "<f8",
      len: [0],
      data: <<>>
    })

    assert cycle.id in Finaliser.sweep()
    eventually(fn -> Finaliser.idle?() end)

    assert %{state: :done, sample_count: 4, channel_roles: ["t", "u"]} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "t") == [0.0, 0.5, 1.0, 1.5]
    assert channel_values(cycle.id, "u") == []
  end

  test "sweep_session finalises only the targeted session's orphaned cycles" do
    node_a = node_with_incremental_controller() |> archived()
    node_b = node_with_incremental_controller() |> archived()

    cycle_a =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node_a.uuid,
        controller: "queue",
        started_at: dt(@t0),
        acquisition: @t0,
        state: :open
      })

    cycle_b =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node_b.uuid,
        controller: "queue",
        started_at: dt(@t0),
        acquisition: @t0,
        state: :open
      })

    store_chunks(cycle_a.id, 3)
    store_chunks(cycle_b.id, 3)

    assert Finaliser.sweep_session(node_a.uuid) == [cycle_a.id]
    eventually(fn -> Finaliser.idle?() end)

    assert %{state: :done, sample_count: 3} = cycle_by_id(cycle_a.id)
    assert chunks(cycle_a.id) == []

    # Session B was untouched
    assert %{state: :open} = cycle_by_id(cycle_b.id)
    assert length(chunks(cycle_b.id)) == 2
  end

  test "sweep cleans up leftover chunks of an already-done cycle" do
    node = node_with_incremental_controller()

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        ended_at: dt(@t0 + 5),
        acquisition: @t0,
        state: :done,
        complete: true,
        sample_count: 2
      })

    # the service stopped after the cycle was stored, before the chunks were
    # deleted
    for {role, name} <- @roles, do: store_channel(cycle.id, role, name, [1.0, 2.0])
    store_chunks(cycle.id, 2)
    assert length(chunks(cycle.id)) == 2

    assert cycle.id in Finaliser.sweep()
    eventually(fn -> Finaliser.idle?() end)

    assert chunks(cycle.id) == []
    assert %{state: :done, complete: true} = cycle_by_id(cycle.id)
    # what is stored is not written again
    assert channel_values(cycle.id, "u") == [1.0, 2.0]
  end

  defp store_channel(cycle_id, role, name, values) do
    data = for v <- values, into: <<>>, do: <<v::float-little-64>>
    channel = %{role: role, channel: name, result: %{"type" => "matrix"}, unit: nil}
    data = %{elementtype: "<f8", len: [length(values)], data: data}
    SecNodes.store_acquisition_channel_data!(Common.channel_row(cycle_id, channel, data, 1))
  end

  # The database refuses the data of channel "u"
  defp refuse_u(error) do
    put_env(:acquisition_store_channel, fn
      %{role: "u"} -> {:error, error}
      row -> SecNodes.store_acquisition_channel_data(row)
    end)
  end

  defp accept_all,
    do: put_env(:acquisition_store_channel, &SecNodes.store_acquisition_channel_data/1)

  # logs the failed store
  @tag :capture_log
  test "a cycle is not done, and keeps its chunks, until every channel is stored" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, complete: true, ended_at: dt(@t0 + 5))

    for error <- [%DBConnection.ConnectionError{message: "down"}, :never] do
      refuse_u(error)
      assert {:retry, _} = Finaliser.finalise_cycle(cycle.id, budget: 50)
      assert %{state: :pending, complete: true} = cycle_by_id(cycle.id)
      assert length(chunks(cycle.id)) == 2
    end

    accept_all()
    assert :ok = Finaliser.finalise_cycle(cycle.id)
    assert %{state: :done, complete: true, channel_roles: ["t", "u"]} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0]
    assert chunks(cycle.id) == []
  end

  # logs the failed joins
  @tag :capture_log
  test "a channel whose chunks can't be joined keeps its cycle unfinished" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))
    import Ecto.Query, only: [from: 2]
    u = from(c in AcquisitionChannelChunk, where: c.cycle_id == ^cycle.id and c.role == "u")

    # the first samples are missing, or their type is unknown
    for change <- [[start: 1], [start: 0, elementtype: "<f3"]] do
      SecantService.Repo.update_all(u, set: change)
      assert {:retry, :store_failed} = Finaliser.finalise_cycle(cycle.id)
      assert %{state: :pending} = cycle_by_id(cycle.id)
      assert length(chunks(cycle.id)) == 2
    end
  end

  test "chunks left on a done cycle are stored before they are deleted" do
    node = node_with_incremental_controller()
    cycle = chunked_cycle(node, state: :done, sample_count: 0, ended_at: dt(@t0 + 5))
    store_channel(cycle.id, "t", "queue_t", [7.0, 8.0, 9.0])

    assert :ok = Finaliser.finalise_cycle(cycle.id)
    done = cycle_by_id(cycle.id)
    assert %{state: :done, channel_roles: ["t", "u"], sample_count: 3} = done
    assert done.data_bytes > 0
    assert channel_values(cycle.id, "t") == [7.0, 8.0, 9.0]
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0]
    assert chunks(cycle.id) == []
  end

  # samples `from` to `from + count - 1`, as `store_chunks/3` stores the first
  defp store_more(cycle_id, role, from, count) do
    SecNodes.store_acquisition_chunk!(%{
      cycle_id: cycle_id,
      role: role,
      acquisition: @t0,
      start: from,
      count: count,
      elementtype: "<f8",
      len: [count],
      data: role |> chunk_blob(from + count) |> binary_part(from * 8, count * 8)
    })
  end

  # logs the chunks it keeps
  @tag :capture_log
  test "chunks after a gap are kept, and stored once the gap is closed" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, complete: true, ended_at: dt(@t0 + 5))
    store_more(cycle.id, "u", 5, 3)

    for _ <- 1..2 do
      assert :ok = Finaliser.finalise_cycle(cycle.id)
      assert %{state: :done, complete: false, sample_count: 3} = cycle_by_id(cycle.id)
      assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0]
      assert [%{role: "u"}, %{role: "u"}] = chunks(cycle.id)
    end

    store_more(cycle.id, "u", 3, 2)
    assert :ok = Finaliser.finalise_cycle(cycle.id)
    assert %{state: :done, sample_count: 8} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "u") == for(k <- 0..7, do: k * 10.0)
    assert chunks(cycle.id) == []
  end

  defp claim_elsewhere(cycle_id),
    do: Task.await(Task.async(fn -> Finaliser.claim(cycle_id) end))

  test "a cycle belongs to one process: its recorder or the job that finalises it" do
    node = node_with_incremental_controller()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))

    assert Finaliser.claim(cycle.id)
    job = Task.async(fn -> Finaliser.finalise_cycle(cycle.id) end)
    assert :ok = Task.await(job)
    assert %{state: :pending} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 2
    Finaliser.release(cycle.id)

    test_pid = self()

    put_env(:acquisition_store_channel, fn row ->
      send(test_pid, {:claimed?, claim_elsewhere(cycle.id)})
      SecNodes.store_acquisition_channel_data(row)
    end)

    assert :ok = Finaliser.finalise_cycle(cycle.id)
    for _ <- 1..2, do: assert_received({:claimed?, false})
    assert %{state: :done, sample_count: 3} = cycle_by_id(cycle.id)
    assert claim_elsewhere(cycle.id)
  end

  test "a cycle handed over while a job for it runs is finalised again" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))
    test_pid = self()

    put_env(:acquisition_store_channel, fn row ->
      send(test_pid, {:storing, row.role, self()})
      receive do: (:go_on -> :ok)
      SecNodes.store_acquisition_channel_data(row)
    end)

    Finaliser.enqueue(cycle.id)
    assert_receive {:storing, _, job}, 1_000
    store_more(cycle.id, "t", 3, 2)
    Finaliser.enqueue(cycle.id)
    accept_all()
    send(job, :go_on)

    eventually(fn -> Finaliser.idle?() end)
    assert %{state: :done, sample_count: 5} = cycle_by_id(cycle.id)
    assert [] = chunks(cycle.id)
  end

  test "chunks that arrive while the cycle is finished are stored by the next run" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))

    put_env(:acquisition_store_channel, fn row ->
      with "u" <- row.role, do: store_more(cycle.id, "u", 3, 2)
      SecNodes.store_acquisition_channel_data(row)
    end)

    assert :ok = Finaliser.finalise_cycle(cycle.id)
    assert %{state: :done, sample_count: 3} = cycle_by_id(cycle.id)
    assert [%{role: "u"}, %{role: "u"}] = chunks(cycle.id)

    accept_all()
    assert :ok = Finaliser.finalise_cycle(cycle.id)
    assert %{state: :done, sample_count: 5} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0, 30.0, 40.0]
    assert chunks(cycle.id) == []
  end

  test "chunks of another acquisition are kept" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))
    import Ecto.Query, only: [from: 2]
    store_more(cycle.id, "u", 1, 1)
    other = from(c in AcquisitionChannelChunk, where: c.cycle_id == ^cycle.id and c.start == 1)
    SecantService.Repo.update_all(other, set: [acquisition: @t0 + 1])

    assert :ok = Finaliser.finalise_cycle(cycle.id)
    assert %{state: :done, channel_roles: ["t", "u"]} = cycle_by_id(cycle.id)
    assert [%{role: "u"}, %{role: "u"}] = chunks(cycle.id)
  end

  # logs the chunks it keeps
  @tag :capture_log
  test "channels stored later are thinned like those a done cycle has" do
    node = node_with_incremental_controller() |> archived()
    points = Decode.thin_points()

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        ended_at: dt(@t0 + 5),
        acquisition: @t0,
        state: :pending
      })

    store_chunks(cycle.id, points)
    store_more(cycle.id, "u", points + 1, 1)
    assert :ok = Finaliser.finalise_cycle(cycle.id)

    store_more(cycle.id, "u", points, 1)
    assert :ok = Finaliser.finalise_cycle(cycle.id)
    assert %{sample_count: count} = cycle_by_id(cycle.id)
    assert count == points + 2
    assert {:ok, [_ | _]} = AcquisitionData.aligned_rows(cycle.id, ["u"])
  end

  # logs the chunks it keeps
  @tag :capture_log
  test "chunks of a channel that is not described are kept and don't hold up the cycle" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))
    import Ecto.Query, only: [from: 2]
    u = from(c in AcquisitionChannelChunk, where: c.cycle_id == ^cycle.id and c.role == "u")
    SecantService.Repo.update_all(u, set: [role: "gone"])

    # also when the next sweep finds them on the done cycle
    for _ <- 1..2 do
      assert :ok = Finaliser.finalise_cycle(cycle.id)
      assert %{state: :done, complete: false, channel_roles: ["t"]} = cycle_by_id(cycle.id)
      assert [%{role: "gone"}] = chunks(cycle.id)
    end
  end

  # logs the failed store
  @tag :capture_log
  test "a cycle that can't be stored is tried again after growing pauses, not by every sweep" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))
    refuse_u(:never)
    assert Finaliser.sweep() == [cycle.id]

    pauses =
      for _ <- 1..10 do
        eventually(fn -> is_map_key(:sys.get_state(Finaliser).retry_timers, cycle.id) end)
        assert Finaliser.sweep() == []
        timer = :sys.get_state(Finaliser).retry_timers[cycle.id]
        pause = Process.cancel_timer(timer)
        # as if it was over
        send(Finaliser, {:retry, cycle.id, []})
        :sys.get_state(Finaliser)
        pause
      end

    assert_in_delta hd(pauses), 10_000, 2_000
    assert_in_delta Enum.at(pauses, 1), 20_000, 2_000
    assert_in_delta List.last(pauses), :timer.minutes(30), 2_000

    eventually(fn -> is_map_key(:sys.get_state(Finaliser).retry_timers, cycle.id) end)
    accept_all()
    # handed over by its recorder: at once
    Finaliser.enqueue(cycle.id)
    eventually(fn -> Finaliser.idle?() end)
    assert %{state: :done, channel_roles: ["t", "u"]} = cycle_by_id(cycle.id)
    assert :sys.get_state(Finaliser).failures == %{}
  end

  test "sweep skips the cycles a recorder has claimed" do
    node = node_with_incremental_controller() |> archived()

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        acquisition: @t0,
        state: :open
      })

    store_chunks(cycle.id, 3)

    assert Finaliser.claim(cycle.id)

    refute cycle.id in Finaliser.sweep()
    assert %{state: :open} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 2
  end

  defp chunked_cycle(node, attrs) do
    cycle =
      SecNodes.record_acquisition_cycle!(
        Map.merge(
          %{
            id: Ecto.UUID.generate(),
            sec_node_id: node.uuid,
            controller: "queue",
            started_at: dt(@t0),
            acquisition: @t0
          },
          Map.new(attrs)
        )
      )

    store_chunks(cycle.id, 3)
    cycle
  end

  test "sweep leaves the cycles of an active session that is not recorded yet, until it ends" do
    node = node_with_incremental_controller()
    open = chunked_cycle(node, state: :open)
    pending = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))
    long_ago(pending)

    assert Finaliser.sweep() == []
    assert Finaliser.sweep_session(node.uuid) == []
    assert length(chunks(open.id)) == 2

    archived(node)
    assert Enum.sort(Finaliser.sweep()) == Enum.sort([open.id, pending.id])
    eventually(fn -> Finaliser.idle?() end)
    assert %{state: :done, sample_count: 3} = cycle_by_id(open.id)
    assert %{state: :done, sample_count: 3} = cycle_by_id(pending.id)
  end

  # last written longer ago than a pending cycle may wait
  defp long_ago(cycle) do
    import Ecto.Query, only: [from: 2]
    at = DateTime.add(DateTime.utc_now(), -60)

    {1, _} =
      SecantService.Repo.update_all(from(c in AcquisitionCycle, where: c.id == ^cycle.id),
        set: [updated_at: at]
      )
  end

  test "sweep takes a pending cycle from running services once their recorder passed it by" do
    node = node_with_incremental_controller()
    open = chunked_cycle(node, state: :open)
    pending = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))

    # services of the session run
    {:ok, _} = Registry.register(Registry.NodeServices, {:finaliser_test, node.uuid}, node.uuid)
    long_ago(pending)

    # its recorder has not read its unfinished cycles yet, e.g. on a slow database
    assert Finaliser.sweep() == []

    # that of another controller has
    Common.register_ready(node.uuid, ["other"])
    assert Finaliser.sweep() == []

    Common.register_ready(node.uuid, ["queue"])
    assert Finaliser.sweep() == [pending.id]
    eventually(fn -> Finaliser.idle?() end)
    assert %{state: :open} = cycle_by_id(open.id)
  end

  test "sweep ignores end-of-cycle pending cycles without chunks or acquisition id" do
    node = node_with_incremental_controller() |> archived()

    end_of_cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: dt(@t0),
        ended_at: dt(@t0 + 2),
        state: :pending
      })

    refute end_of_cycle.id in Finaliser.sweep()
    assert %{state: :pending} = cycle_by_id(end_of_cycle.id)
  end
end
