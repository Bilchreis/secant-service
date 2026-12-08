defmodule SecantService.SecNodes.AcquisitionCycleTest do
  use SecantService.DataCase, async: true

  require Ash.Query

  alias SecantService.SecNodes
  alias SecantService.SecNodes.{AcquisitionChannelData, AcquisitionCycle, SecNode}

  @t0 ~U[2026-12-08 10:00:00.000000Z]

  setup do
    %{node: generate(sec_node())}
  end

  defp cycle(node, attrs \\ %{}) do
    Map.merge(
      %{id: Ecto.UUID.generate(), sec_node_id: node.uuid, controller: "queue", started_at: @t0},
      Map.new(attrs)
    )
  end

  defp channel(cycle_id, role, bytes \\ <<1.0::float-little-64>>) do
    %{
      cycle_id: cycle_id,
      role: role,
      channel: "queue_#{role}",
      datainfo: %{"type" => "array"},
      elementtype: "<f8",
      len: [div(byte_size(bytes), 8)],
      data: bytes,
      thin: bytes,
      thin_stride: 1,
      byte_size: 2 * byte_size(bytes)
    }
  end

  test "a done cycle is not changed by a late upsert", %{node: node} do
    row = cycle(node)
    SecNodes.record_acquisition_cycle!(row)

    done = %{row | started_at: @t0} |> Map.merge(%{state: :done, complete: true, ended_at: @t0})
    SecNodes.record_acquisition_cycle!(done)

    SecNodes.record_acquisition_cycle!(Map.merge(row, %{state: :pending, complete: false}))

    assert %{state: :done, complete: true} = SecNodes.get_acquisition_cycle!(row.id)
  end

  test "a second open cycle of the same controller is refused", %{node: node} do
    SecNodes.record_acquisition_cycle!(cycle(node))
    assert {:error, error} = SecNodes.record_acquisition_cycle(cycle(node))
    assert inspect(error) =~ "acquisition_cycles_one_open_per_controller_index"

    # another controller, or the same once the first is no longer open
    assert {:ok, _} = SecNodes.record_acquisition_cycle(cycle(node, controller: "other"))
  end

  test "channel data is not selected by default", %{node: node} do
    %{id: id} = SecNodes.record_acquisition_cycle!(cycle(node))
    SecNodes.store_acquisition_channel_data!(channel(id, "t"))

    [row] = AcquisitionChannelData |> Ash.Query.filter(cycle_id == ^id) |> Ash.read!()
    assert %Ash.NotLoaded{} = row.data
    assert %Ash.NotLoaded{} = row.thin

    [row] =
      AcquisitionChannelData
      |> Ash.Query.filter(cycle_id == ^id)
      |> Ash.Query.load([:data])
      |> Ash.read!()

    assert row.data == <<1.0::float-little-64>>
  end

  test "storing a channel twice keeps one row", %{node: node} do
    %{id: id} = SecNodes.record_acquisition_cycle!(cycle(node))
    SecNodes.store_acquisition_channel_data!(channel(id, "t"))
    SecNodes.store_acquisition_channel_data!(channel(id, "t", <<2.0::float-little-64>>))

    assert [row] =
             AcquisitionChannelData
             |> Ash.Query.filter(cycle_id == ^id)
             |> Ash.Query.load([:data])
             |> Ash.read!()

    assert row.data == <<2.0::float-little-64>>
  end

  test "destroying the session deletes its cycles and their data", %{node: node} do
    %{id: id} = SecNodes.record_acquisition_cycle!(cycle(node))
    SecNodes.store_acquisition_channel_data!(channel(id, "t"))

    Ash.destroy!(node)

    assert Ash.read!(Ash.Query.filter(AcquisitionCycle, id == ^id)) == []
    assert Ash.read!(Ash.Query.filter(AcquisitionChannelData, cycle_id == ^id)) == []
  end

  test "the session's disk size includes its acquisition data", %{node: node} do
    assert %{disk_size_bytes: 0} = Ash.load!(node, :disk_size_bytes)

    SecNodes.record_acquisition_cycle!(cycle(node, state: :done, data_bytes: 1_234))
    SecNodes.record_acquisition_cycle!(cycle(node, state: :done, data_bytes: 66))

    assert %{disk_size_bytes: 1_300} = Ash.load!(node, :disk_size_bytes)

    # and sorts by it, as the data browser does
    assert [_ | _] =
             SecNode
             |> Ash.Query.sort(disk_size_bytes: :desc)
             |> Ash.Query.limit(1)
             |> Ash.read!()
  end

  test "a session's cycles, newest first, with their channel roles", %{node: node} do
    old = SecNodes.record_acquisition_cycle!(cycle(node, state: :done))

    new =
      SecNodes.record_acquisition_cycle!(
        cycle(node, started_at: DateTime.add(@t0, 60), controller: "other")
      )

    SecNodes.store_acquisition_channel_data!(channel(old.id, "u"))
    SecNodes.store_acquisition_channel_data!(channel(old.id, "t"))

    assert [%{id: new_id, channel_roles: []}, %{id: old_id, channel_roles: ["t", "u"]}] =
             SecNodes.acquisition_cycles_of_session!(node.uuid)

    assert {new_id, old_id} == {new.id, old.id}
    assert [%{id: ^new_id}] = SecNodes.unfinished_acquisition_cycles!(node.uuid)
  end
end
