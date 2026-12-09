defmodule SecantService.AcquisitionDataTest do
  use SecantService.DataCase, async: true

  alias SecantService.AcquisitionData
  alias SecantService.AcquisitionData.Decode
  alias SecantService.SecNodes

  @start ~U[2026-12-08 10:00:00.000000Z]
  @start_us 1_796_724_000_000_000

  defp cycle(channels) do
    node = generate(sec_node())

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: @start,
        state: :done
      })

    for {role, values} <- channels do
      {:ok, stored} =
        Decode.normalise({:array, :f8}, %{"type" => "array", "maxlen" => 10_000_000}, values)

      {stride, thin} = Decode.thin(stored)

      SecNodes.store_acquisition_channel_data!(%{
        cycle_id: cycle.id,
        role: role,
        channel: "queue_#{role}",
        elementtype: stored.elementtype,
        len: stored.len,
        data: stored.data,
        thin: thin,
        thin_stride: stride,
        byte_size: 0
      })
    end

    cycle
  end

  test "the spec's example" do
    cycle = cycle(%{"t" => [0.0, 0.5], "u" => [1.0, 1.1], "i" => [2.0, 2.2]})

    assert DateTime.to_unix(@start, :microsecond) == @start_us

    assert {:ok, [[@start_us, 1.0, 2.0], [t1, 1.1, 2.2]]} =
             AcquisitionData.aligned_rows(cycle.id, ["u", "i"])

    assert t1 == @start_us + 500_000
  end

  test "channels of different lengths are not aligned" do
    cycle = cycle(%{"t" => [0.0, 0.5], "u" => [1.0]})
    assert {:error, :not_aligned} = AcquisitionData.aligned_rows(cycle.id, ["u"])
  end

  test "a missing channel is not aligned" do
    cycle = cycle(%{"t" => [0.0, 0.5], "u" => [1.0, 1.1]})
    assert {:error, :not_aligned} = AcquisitionData.aligned_rows(cycle.id, ["u", "i"])
  end

  test "a cycle without a time channel" do
    cycle = cycle(%{"u" => [1.0, 1.1]})
    assert {:error, :no_time_channel} = AcquisitionData.aligned_rows(cycle.id, ["u"])
  end

  test "an unknown cycle" do
    assert {:error, :not_found} = AcquisitionData.aligned_rows(Ecto.UUID.generate(), ["u"])
  end

  test "thinned rows are the full rows at the thinned indices" do
    n = 50_000
    t = Enum.map(0..(n - 1), &(&1 * 0.001))
    u = Enum.map(0..(n - 1), &(&1 * 2.0))
    cycle = cycle(%{"t" => t, "u" => u})

    {:ok, thinned} = AcquisitionData.aligned_rows(cycle.id, ["u"])
    {:ok, full} = AcquisitionData.aligned_rows(cycle.id, ["u"], full: true)

    assert length(full) == n
    # stride 3 for 50 000 points: 16 667 rows
    assert length(thinned) == 16_667
    assert thinned == Enum.take_every(full, 3)
  end
end
