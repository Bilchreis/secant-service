defmodule SecantService.AcquisitionRecorderFinaliserTest do
  use SecantService.DataCase, async: false

  import ExUnit.CaptureLog

  require Ash.Query

  alias SecantService.AcquisitionData
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.{Common, Finaliser}
  alias SecantService.FinaliserJobs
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

    queued = FinaliserJobs.sweep()
    assert cycle.id in queued

    FinaliserJobs.run()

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

    assert cycle.id in FinaliserJobs.sweep()
    FinaliserJobs.run()

    assert %{state: :done, sample_count: 4, channel_roles: ["t", "u"]} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "t") == [0.0, 0.5, 1.0, 1.5]
    assert channel_values(cycle.id, "u") == []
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

    store_chunks(cycle.id, 2)
    assert length(chunks(cycle.id)) == 2

    assert cycle.id in FinaliserJobs.sweep()
    FinaliserJobs.run()

    assert chunks(cycle.id) == []
    assert %{state: :done, complete: true} = cycle_by_id(cycle.id)
  end

  test "sweep skips cycles currently registered in Registry.AcquisitionPolling" do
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

    {:ok, _} = Registry.register(Registry.AcquisitionPolling, cycle.id, nil)
    on_exit(fn -> Registry.unregister(Registry.AcquisitionPolling, cycle.id) end)

    refute cycle.id in FinaliserJobs.sweep()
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

    assert FinaliserJobs.sweep() == []
    assert length(chunks(open.id)) == 2

    archived(node)
    assert Enum.sort(FinaliserJobs.sweep()) == Enum.sort([open.id, pending.id])
    FinaliserJobs.run()
    assert %{state: :done, sample_count: 3} = cycle_by_id(open.id)
    assert %{state: :done, sample_count: 3} = cycle_by_id(pending.id)
  end

  test "sweep takes a pending cycle from running services once their recorder passed it by" do
    node = node_with_incremental_controller()
    open = chunked_cycle(node, state: :open)
    pending = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5))

    # services of the session run
    {:ok, _} = Registry.register(Registry.NodeServices, {:finaliser_test, node.uuid}, node.uuid)

    # its recorder has not read its unfinished cycles yet, e.g. on a slow database
    assert FinaliserJobs.sweep() == []

    # that of another controller has
    Common.register_ready(node.uuid, ["other"])
    assert FinaliserJobs.sweep() == []

    Common.register_ready(node.uuid, ["queue"])
    assert FinaliserJobs.sweep() == [pending.id]
    FinaliserJobs.run()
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

    refute end_of_cycle.id in FinaliserJobs.sweep()
    assert %{state: :pending} = cycle_by_id(end_of_cycle.id)
  end

  # -- no sample is lost --------------------------------------------------------

  defp store_part(cycle, role, start, values) do
    SecNodes.store_acquisition_chunk!(%{
      cycle_id: cycle.id,
      role: role,
      acquisition: @t0,
      start: start,
      count: length(values),
      elementtype: "<f8",
      len: [length(values)],
      data: for(v <- values, into: <<>>, do: <<v * 1.0::float-little-64>>)
    })
  end

  defp stored(cycle_id), do: SecNodes.stored_acquisition_channels(cycle_id) |> elem(1)

  defp put_store(fun) do
    Application.put_env(:secant_service, :acquisition_store_channel, fun)
    on_exit(fn -> Application.delete_env(:secant_service, :acquisition_store_channel) end)
  end

  test "a cycle with a refused channel keeps its chunks, and is done once the channel is taken" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 5), complete: true)

    put_store(fn
      %{role: "u"} -> {:error, Ash.Error.to_error_class("refused")}
      row -> SecNodes.store_acquisition_channel_data(row)
    end)

    FinaliserJobs.sweep()
    log = capture_log(fn -> assert %{discard: 1} = FinaliserJobs.run() end)
    assert log =~ cycle.id
    assert log =~ "channel u"

    assert %{state: :pending} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 2
    assert {:ok, rows} = AcquisitionData.aligned_rows(cycle.id, ["u"])
    assert length(rows) == 3

    Application.delete_env(:secant_service, :acquisition_store_channel)
    assert FinaliserJobs.sweep() == [cycle.id]
    FinaliserJobs.run()

    assert %{state: :done, complete: true, channel_roles: ["t", "u"]} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0]
    assert chunks(cycle.id) == []
  end

  test "a cycle whose channels are not described keeps its chunks" do
    node = generate(sec_node()) |> archived()
    cycle = chunked_cycle(node, state: :pending)

    FinaliserJobs.sweep()
    assert capture_log(fn -> FinaliserJobs.run() end) =~ "not described"
    assert %{state: :pending} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 2
  end

  test "chunks with a gap are kept" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)
    store_part(cycle, "u", 5, [50, 60])

    FinaliserJobs.sweep()
    assert capture_log(fn -> FinaliserJobs.run() end) =~ "only 3 of 7 samples"
    assert %{state: :pending} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 3
  end

  test "samples that turn up after a cycle is done are added, and change none that is stored" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)
    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert chunks(cycle.id) == []

    # a recorder that was started again fetched "u" from the start, and the end of "t"
    store_part(cycle, "u", 0, [7, 7, 7, 30, 40])
    store_part(cycle, "t", 2, [7, 1.5])
    assert FinaliserJobs.sweep() == [cycle.id]
    FinaliserJobs.run()

    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0, 30.0, 40.0]
    assert channel_values(cycle.id, "t") == [0.0, 0.5, 1.0, 1.5]
    assert chunks(cycle.id) == []
  end

  test "all channels keep one stride when a late part makes one longer" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)
    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert [1, 1] = Enum.map(stored(cycle.id), & &1.thin_stride)

    store_part(cycle, "u", 3, Enum.to_list(1..30_000))
    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert [2, 2] = Enum.map(stored(cycle.id), & &1.thin_stride)
    assert channel_values(cycle.id, "t") == [0.0, 0.5, 1.0]
  end

  test "a stride that could not be stored for all channels is stored by the next job" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)
    FinaliserJobs.sweep()
    FinaliserJobs.run()
    store_part(cycle, "t", 3, Enum.to_list(1..30_000))

    put_store(fn
      %{role: "u"} -> {:error, :refused}
      row -> SecNodes.store_acquisition_channel_data(row)
    end)

    FinaliserJobs.sweep()
    capture_log(fn -> assert %{discard: 1} = FinaliserJobs.run() end)
    assert [_ | _] = chunks(cycle.id)

    Application.delete_env(:secant_service, :acquisition_store_channel)
    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert [2, 2] = Enum.map(stored(cycle.id), & &1.thin_stride)
    assert chunks(cycle.id) == []
  end

  test "a chunk stored while its cycle is joined is not deleted with the others" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)

    put_store(fn row ->
      if row.role == "u", do: store_part(cycle, "u", 3, [30])
      SecNodes.store_acquisition_channel_data(row)
    end)

    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert %{state: :done} = cycle_by_id(cycle.id)
    assert [%{role: "u", start: 3}] = chunks(cycle.id)

    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0, 30.0]
    assert chunks(cycle.id) == []
  end

  # -- whose turn it is ---------------------------------------------------------

  test "a job from before leaves a cycle that its recorder has taken up again" do
    node = node_with_incremental_controller() |> archived()
    open = chunked_cycle(node, state: :open)
    pending = chunked_cycle(node, state: :pending)
    assert length(FinaliserJobs.sweep()) == 2

    # the session is recorded again, and its recorder polls one of them
    SecNodes.reactivate_sec_node!(SecNodes.get_sec_node!(node.uuid))
    {:ok, _} = Registry.register(Registry.NodeServices, {:finaliser_test, node.uuid}, node.uuid)
    Common.register_ready(node.uuid, ["queue"])
    {:ok, _} = Registry.register(Registry.AcquisitionPolling, pending.id, nil)

    assert %{success: 2} = FinaliserJobs.run()
    assert %{state: :open} = cycle_by_id(open.id)
    assert %{state: :pending} = cycle_by_id(pending.id)
    assert length(chunks(open.id) ++ chunks(pending.id)) == 4
  end

  test "a cycle taken up while it is joined is not done" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)

    put_store(fn row ->
      Registry.register(Registry.AcquisitionPolling, cycle.id, nil)
      SecNodes.store_acquisition_channel_data(row)
    end)

    FinaliserJobs.sweep()
    assert %{success: 1} = FinaliserJobs.run()
    assert %{state: :pending} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 2
  end

  test "what a recorder that was started again wrote during the join is not overwritten" do
    node = node_with_incremental_controller() |> archived()
    ended_at = dt(@t0 + 5)
    cycle = chunked_cycle(node, state: :pending, ended_at: dt(@t0 + 9), complete: false)

    # it fetched the rest, and has handed the cycle over again
    put_store(fn row ->
      if row.role == "u" do
        store_part(cycle, "u", 3, [30])

        SecNodes.record_acquisition_cycle!(%{
          id: cycle.id,
          sec_node_id: node.uuid,
          controller: "queue",
          started_at: cycle.started_at,
          ended_at: ended_at,
          acquisition: @t0,
          state: :pending,
          complete: true
        })
      end

      SecNodes.store_acquisition_channel_data(row)
    end)

    FinaliserJobs.sweep()
    assert %{success: 1} = FinaliserJobs.run()
    assert %{state: :pending, complete: true} = cycle_by_id(cycle.id)
    assert length(chunks(cycle.id)) == 3

    Application.delete_env(:secant_service, :acquisition_store_channel)
    FinaliserJobs.sweep()
    FinaliserJobs.run()
    assert %{state: :done, complete: true, ended_at: ^ended_at} = cycle_by_id(cycle.id)
    assert channel_values(cycle.id, "u") == [0.0, 10.0, 20.0, 30.0]
  end

  test "nothing is finalised before the web server runs" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)
    :ok = Supervisor.terminate_child(SecantService.Supervisor, SecantService.RecordingControl)

    on_exit(fn ->
      Supervisor.restart_child(SecantService.Supervisor, SecantService.RecordingControl)
    end)

    refute Finaliser.turn?(cycle, :processed)
    assert FinaliserJobs.sweep() == []
  end

  test "a cycle has one job at a time, however often it is handed over" do
    node = node_with_incremental_controller() |> archived()
    cycle = chunked_cycle(node, state: :pending)

    for _ <- 1..3 do
      assert :ok = Finaliser.enqueue(cycle.id)
      assert FinaliserJobs.waiting() == [cycle.id]
    end

    assert FinaliserJobs.sweep() == [cycle.id]
  end

  test "the sweep runs next to the triggers of the resources" do
    config =
      AshOban.config(
        Application.fetch_env!(:secant_service, :ash_domains),
        :secant_service |> Application.fetch_env!(Oban) |> Keyword.delete(:testing)
      )

    workers = for {_cron, worker, _opts} <- crontab(config[:plugins]), do: worker
    assert Finaliser in workers
    assert SecantService.SecNodes.SecNode.AshOban.Scheduler.CleanupOldNodes in workers
    assert %Oban.Config{} = Oban.Config.new(config)
  end

  defp crontab(plugins) do
    {_plugin, opts} = Enum.find(plugins, &match?({Oban.Plugins.Cron, _}, &1))

    Enum.map(opts[:crontab], fn
      {cron, worker} -> {cron, worker, []}
      entry -> entry
    end)
  end
end
