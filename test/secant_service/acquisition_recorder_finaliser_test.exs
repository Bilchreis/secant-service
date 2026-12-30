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

  test "nothing is swept while another copy of the service records" do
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

    store_chunks(cycle.id, 4)
    # or may have taken over
    SecantService.NodeFixtures.set_recording_status(:recording, confirmed?: false)
    assert Finaliser.sweep() == []
    SecantService.NodeFixtures.set_recording_status({:waiting, :other_copy})

    assert Finaliser.sweep() == []
    assert Finaliser.sweep_session(node.uuid) == []
    assert %{state: :open} = cycle_by_id(cycle.id)

    # it takes over
    SecantService.NodeFixtures.set_recording_status(:recording)
    assert cycle.id in Finaliser.sweep()
    eventually(fn -> Finaliser.idle?() end)
    assert %{state: :done} = cycle_by_id(cycle.id)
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

    store_chunks(cycle.id, 2)
    assert length(chunks(cycle.id)) == 2

    assert cycle.id in Finaliser.sweep()
    eventually(fn -> Finaliser.idle?() end)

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
