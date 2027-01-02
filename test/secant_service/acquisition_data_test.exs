defmodule SecantService.AcquisitionDataTest do
  use SecantService.DataCase, async: true

  import SecantService.PlottedRows

  alias SecantService.AcquisitionData
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.Common
  alias SecantService.Repo
  alias SecantService.SecNodes

  @start ~U[2026-12-08 10:00:00.000000Z]
  @start_us 1_796_724_000_000_000
  @start_ms 1_796_724_000_000

  # a zoom into a long cycle, which reads the stored samples unthinned: shorter
  # than the cycle, but long enough for all samples of these tests
  @long [ended_at: DateTime.add(@start, 1, :day), sample_count: nil]
  @zoom [window: {@start_us - 1, @start_us + 3_600_000_000}, max: 100_000]

  defp cycle(channels, opts \\ []) do
    node = Keyword.get_lazy(opts, :node, fn -> generate(sec_node()) end)
    started_at = Keyword.get(opts, :started_at, @start)
    ended_at = Keyword.get(opts, :ended_at)
    acquisition = Keyword.get(opts, :acquisition)
    state = Keyword.get(opts, :state, :done)
    complete = Keyword.get(opts, :complete, false)
    controller = Keyword.get(opts, :controller, "queue")

    sample_count =
      Keyword.get_lazy(opts, :sample_count, fn ->
        channels |> Map.values() |> Enum.map(&length/1) |> Enum.max(fn -> nil end)
      end)

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: controller,
        started_at: started_at,
        ended_at: ended_at,
        acquisition: acquisition,
        sample_count: sample_count,
        complete: complete,
        state: state
      })

    for {role, values} <- channels do
      {:ok, stored} =
        Decode.normalise({:array, :f8}, %{"type" => "array", "maxlen" => 10_000_000}, values)

      {stride, thin} = Decode.thin(stored)

      SecNodes.store_acquisition_channel_data!(%{
        cycle_id: cycle.id,
        role: role,
        channel: "#{controller}_#{role}",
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

  defp store_chunk(cycle_id, role, start_idx, values, acq_id \\ 1_796_724_000.0) do
    {:ok, stored} =
      Decode.normalise({:array, :f8}, %{"type" => "array", "maxlen" => 10_000_000}, values)

    SecNodes.store_acquisition_chunk!(%{
      cycle_id: cycle_id,
      role: role,
      acquisition: acq_id,
      start: start_idx,
      count: length(values),
      elementtype: stored.elementtype,
      len: stored.len,
      data: stored.data
    })
  end

  test "the spec's example" do
    cycle = cycle(%{"t" => [0.0, 0.5], "u" => [1.0, 1.1], "i" => [2.0, 2.2]})

    assert DateTime.to_unix(@start, :microsecond) == @start_us

    assert [[@start_us, 1.0, 2.0], [t1, 1.1, 2.2]] = plotted_rows(cycle, ["u", "i"])

    assert t1 == @start_us + 500_000
  end

  test "channels of different lengths in a complete cycle are not aligned" do
    cycle = cycle(%{"t" => [0.0, 0.5], "u" => [1.0]}, complete: true)
    assert plotted_rows(cycle, ["u"]) == []
  end

  test "a channel with fewer samples leaves the others of a complete cycle alone" do
    cycle =
      cycle(
        %{"t" => [0.0, 0.5, 1.0], "u" => [1.0, 1.1, 1.2], "index" => [1]},
        [complete: true] ++ @long
      )

    assert [_, _, _] = plotted_rows(cycle, ["u"])
    assert [_, _, _] = plotted_rows(cycle, ["u"], @zoom)
  end

  test "an incomplete cycle is read up to its shortest channel" do
    cycle = cycle(%{"t" => [0.0, 0.5, 1.0], "u" => [1.0, 1.1]}, @long)

    assert [[@start_us, 1.0], [t1, 1.1]] = plotted_rows(cycle, ["u"])
    assert [_, _] = plotted_rows(cycle, ["u"], @zoom)
    assert t1 == @start_us + 500_000
  end

  test "an incomplete cycle's thinned copies of different strides are not aligned" do
    # thinned on their own: "t" with stride 2, "u" with stride 1
    t = for k <- 0..20_004, do: k / 10
    cycle = cycle(%{"t" => t, "u" => [1.0, 1.1, 1.2]}, @long)

    assert plotted_rows(cycle, ["u"]) == []
    assert [_, _, _] = plotted_rows(cycle, ["u"], @zoom)
  end

  test "a missing channel is not aligned" do
    cycle = cycle(%{"t" => [0.0, 0.5], "u" => [1.0, 1.1]})
    assert plotted_rows(cycle, ["u", "i"]) == []
  end

  test "a cycle without a time channel" do
    cycle = cycle(%{"u" => [1.0, 1.1]})
    assert plotted_rows(cycle, ["u"]) == []
  end

  test "thinned rows are the full rows at the thinned indices" do
    n = 50_000
    t = Enum.map(0..(n - 1), &(&1 * 0.001))
    u = Enum.map(0..(n - 1), &(&1 * 2.0))
    cycle = cycle(%{"t" => t, "u" => u}, @long)

    thinned = plotted_rows(cycle, ["u"])
    full = plotted_rows(cycle, ["u"], @zoom)

    assert length(full) == n
    # stride 3 for 50 000 points: 16 667 rows
    assert length(thinned) == 16_667
    assert thinned == Enum.take_every(full, 3)
  end

  describe "transparent reads across chunks and finalised data" do
    test "reads an open cycle from chunks aligned by index" do
      node = generate(sec_node())

      open =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          controller: "queue",
          started_at: @start,
          acquisition: 1_796_724_000.0,
          sample_count: 4,
          state: :open
        })

      store_chunk(open.id, "t", 0, [0.0, 0.5])
      store_chunk(open.id, "t", 2, [1.0, 1.5])
      store_chunk(open.id, "u", 0, [10.0, 11.0, 12.0, 13.0])
      store_chunk(open.id, "i", 0, [1.0, 2.0, 3.0, 4.0])

      assert [
               [@start_us, 10.0, 1.0],
               [t1, 11.0, 2.0],
               [t2, 12.0, 3.0],
               [t3, 13.0, 4.0]
             ] = plotted_rows(open, ["u", "i"])

      assert [t1, t2, t3] == [@start_us + 500_000, @start_us + 1_000_000, @start_us + 1_500_000]
    end

    test "cuts an open cycle with unequal chunk lengths at the shortest channel" do
      node = generate(sec_node())

      open =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          controller: "queue",
          started_at: @start,
          acquisition: 1_796_724_000.0,
          state: :open
        })

      store_chunk(open.id, "t", 0, [0.0, 0.5, 1.0, 1.5])
      store_chunk(open.id, "u", 0, [10.0, 11.0, 12.0, 13.0])
      store_chunk(open.id, "i", 0, [1.0, 2.0])

      assert [[@start_us, 10.0, 1.0], [t1, 11.0, 2.0]] = plotted_rows(open, ["u", "i"])

      assert t1 == @start_us + 500_000
    end

    test "a complete cycle awaiting the Finaliser is not cut" do
      node = generate(sec_node())

      pending =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          controller: "queue",
          started_at: @start,
          acquisition: 1_796_724_000.0,
          complete: true,
          state: :pending
        })

      store_chunk(pending.id, "t", 0, [0.0, 0.5, 1.0, 1.5])
      store_chunk(pending.id, "u", 0, [10.0, 11.0, 12.0, 13.0])
      store_chunk(pending.id, "i", 0, [1.0])

      assert [_, _, _, _] = plotted_rows(pending, ["u"])
      assert plotted_rows(pending, ["i"]) == []
    end

    test "the handoff fallback reads whether the finalised cycle is complete" do
      channels = %{"t" => [0.0, 0.5, 1.0], "i" => [1.0]}

      # still :pending, but the Finaliser has stored the channels and deleted the chunks
      complete = cycle(channels, state: :pending, complete: true)
      incomplete = cycle(channels, state: :pending)

      assert plotted_rows(complete, ["i"]) == []
      assert [_] = plotted_rows(incomplete, ["i"])
    end

    test "finalisation handoff falls back to channel data when chunks are gone" do
      node = generate(sec_node())

      # Cycle still marked :pending, but Finaliser already wrote channel_data and deleted chunks
      pending = cycle(%{"t" => [0.0, 0.5], "u" => [1.0, 2.0]}, node: node, state: :pending)

      assert [[@start_us, 1.0], [t1, 2.0]] = plotted_rows(pending, ["u"])

      assert t1 == @start_us + 500_000
    end
  end

  describe "relative and absolute t channel timestamps" do
    test "infers absolute Unix timestamps without double-adding origin" do
      base_s = 1_700_000_100.25
      started = DateTime.from_unix!(1_700_000_100_250_000, :microsecond)

      c =
        cycle(
          %{
            "t" => [base_s, base_s + 0.5, base_s + 1.0],
            "u" => [1.0, 2.0, 3.0]
          },
          started_at: started,
          acquisition: base_s
        )

      assert [
               [1_700_000_100_250_000, 1.0],
               [1_700_000_100_750_000, 2.0],
               [1_700_000_101_250_000, 3.0]
             ] = plotted_rows(c, ["u"])
    end

    test "falls back to cycle.started_at when acquisition id is 0 or nil" do
      c =
        cycle(%{"t" => [0.0, 1.0], "u" => [5.0, 6.0]},
          started_at: @start,
          acquisition: 0.0
        )

      assert [[@start_us, 5.0], [t1, 6.0]] = plotted_rows(c, ["u"])
      assert t1 == @start_us + 1_000_000
    end

    test "omits samples with NaN timestamps while keeping valid samples in order" do
      node = generate(sec_node())

      c =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          controller: "queue",
          started_at: @start,
          state: :done
        })

      nan = <<0, 0, 0, 0, 0, 0, 0xF8, 0x7F>>
      t_bin = <<0.0::float-little-64, nan::binary, 1.0::float-little-64>>
      u_bin = <<10.0::float-little-64, 20.0::float-little-64, 30.0::float-little-64>>

      for {role, bin} <- [{"t", t_bin}, {"u", u_bin}] do
        SecNodes.store_acquisition_channel_data!(%{
          cycle_id: c.id,
          role: role,
          channel: "queue_#{role}",
          elementtype: "<f8",
          len: [3],
          data: bin,
          thin: bin,
          thin_stride: 1,
          byte_size: byte_size(bin)
        })
      end

      assert [[@start_us, 10.0], [t2, 30.0]] = plotted_rows(c, ["u"])
      assert t2 == @start_us + 1_000_000
    end
  end

  describe "channels as the recorder stores them" do
    defp recorded_cycle(channels, stride) do
      cycle =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: generate(sec_node()).uuid,
          controller: "queue",
          started_at: @start,
          ended_at: @long[:ended_at],
          complete: true,
          state: :done
        })

      for {role, {type, data}} <- channels do
        channel = %{
          role: role,
          channel: "queue_#{role}",
          result: %{"type" => "array"},
          unit: nil
        }

        stored = %{elementtype: type, len: [div(byte_size(data), 8)], data: data}

        cycle.id
        |> Common.channel_row(channel, stored, stride)
        |> SecNodes.store_acquisition_channel_data!()
      end

      cycle
    end

    defp f8(values), do: {"<f8", for(v <- values, into: <<>>, do: <<v::float-little-64>>)}

    test "a short one is read from its data, integers as floats" do
      nan = <<0, 0, 0, 0, 0, 0, 0xF8, 0x7F>>
      t = f8(Enum.map(0..999, &(&1 * 1.0)))
      n = {">i8", for(k <- 0..999, into: <<>>, do: <<k::signed-big-64>>)}
      {"<f8", <<_::binary-size(8), rest::binary>>} = f8(Enum.map(0..999, &(&1 / 2)))

      c = recorded_cycle(%{"t" => t, "n" => n, "u" => {"<f8", nan <> rest}}, 1)

      rows = plotted_rows(c, ["n", "u"])
      # the sample whose "u" is NaN is not drawn
      assert [[_, 1.0, 0.5] | _] = rows
      assert length(rows) == 999
      assert Enum.all?(rows, fn [_, n, _] -> is_float(n) end)

      full = plotted_rows(c, ["n", "u"], @zoom)
      assert [[_, 1, 0.5] | _] = full
      assert length(full) == 999
    end

    test "a long one from its thinned copy, or in full" do
      values = Enum.map(0..999, &(&1 * 1.0))
      c = recorded_cycle(%{"t" => f8(values), "u" => f8(values)}, 100)

      rows = plotted_rows(c, ["u"])
      assert Enum.map(rows, &List.last/1) == Enum.map(0..9, &(&1 * 100.0))

      rows = plotted_rows(c, ["u"], @zoom)
      assert Enum.map(rows, &List.last/1) == values
    end
  end

  test "channels stored compressed cannot be read by earlier versions" do
    # the block that `down` of the migration runs first
    [file] = Path.wildcard("priv/repo/migrations/*_encode_acquisition_data.exs")
    [_, guard] = Regex.run(~r/(DO \$\$.*?END\s+\$\$)/s, File.read!(file))

    cycle(%{"t" => [0.0], "u" => [1.0]})
    assert {:ok, _} = Repo.query(guard)

    Repo.query!("UPDATE acquisition_channel_data SET thin = NULL WHERE role = 'u'")
    assert {:error, %{postgres: %{message: message}}} = Repo.query(guard)
    assert message =~ "earlier versions cannot read"
  end

  describe "time_window/4" do
    test "inserts a nil cycle break between separate cycles and never splices idle gaps" do
      node = generate(sec_node())
      source = %{sec_node_id: node.uuid, controller: "queue", role: "u"}

      # Cycle 1: 10:00:00 .. 10:00:02
      cycle(%{"t" => [0.0, 1.0, 2.0], "u" => [1.0, 2.0, 3.0]},
        node: node,
        started_at: @start,
        ended_at: DateTime.add(@start, 2)
      )

      # Cycle 2: 10:15:00 .. 10:15:02
      c2_start = DateTime.add(@start, 900)

      cycle(%{"t" => [0.0, 1.0], "u" => [10.0, 20.0]},
        node: node,
        started_at: c2_start,
        ended_at: DateTime.add(c2_start, 1)
      )

      win = AcquisitionData.time_window(source, nil, nil)
      assert win.aggregated == false
      assert win.bucket_ms == nil

      # 3 points from cycle 1 + 1 nil break + 2 points from cycle 2
      assert win.values == [1.0, 2.0, 3.0, nil, 10.0, 20.0]

      assert win.timestamps == [
               @start_ms,
               @start_ms + 1_000,
               @start_ms + 2_000,
               @start_ms + 2_001,
               @start_ms + 900_000,
               @start_ms + 901_000
             ]
    end

    test "reads higher-resolution raw data when zoomed into a sub-range of a large cycle" do
      node = generate(sec_node())
      source = %{sec_node_id: node.uuid, controller: "queue", role: "u"}

      # 30,000 samples over 30 seconds (1 kHz) -> thin_stride = 2
      n = 30_000
      t = Enum.map(0..(n - 1), &(&1 * 0.001))
      u = Enum.map(0..(n - 1), &(&1 * 1.0))

      cycle(%{"t" => t, "u" => u},
        node: node,
        started_at: @start,
        ended_at: DateTime.add(@start, 30),
        sample_count: n
      )

      # Full overview is thinned within budget
      overview = AcquisitionData.time_window(source, nil, nil, budget: 1_000)
      assert overview.aggregated == true
      assert is_integer(overview.bucket_ms) and overview.bucket_ms > 0
      assert length(overview.values) <= 1_000

      # Zoomed 1-second slice (1,000 samples) reads raw :data -> every sample unthinned
      zoom =
        AcquisitionData.time_window(source, @start_ms + 5_000, @start_ms + 5_999, budget: 4_000)

      assert zoom.aggregated == false
      assert zoom.bucket_ms == nil
      assert length(zoom.values) == 1_000
      assert hd(zoom.values) == 5_000.0
      assert List.last(zoom.values) == 5_999.0
    end

    test "bounds points across many cycles in batches" do
      node = generate(sec_node())
      source = %{sec_node_id: node.uuid, controller: "queue", role: "u"}

      t = Enum.map(0..199, &(&1 * 0.01))
      u = Enum.map(0..199, &(&1 * 1.0))

      for k <- 0..24 do
        s = DateTime.add(@start, k * 60)

        cycle(%{"t" => t, "u" => u},
          node: node,
          started_at: s,
          ended_at: DateTime.add(s, 2),
          sample_count: 200
        )
      end

      win = AcquisitionData.time_window(source, nil, nil, budget: 500, batch_size: 10)
      assert win.aggregated == true
      real_points = Enum.reject(win.values, &is_nil/1)
      breaks = Enum.count(win.values, &is_nil/1)
      assert breaks == 24
      assert length(real_points) <= 500
    end

    test "can plot the t channel itself" do
      node = generate(sec_node())
      source = %{sec_node_id: node.uuid, controller: "queue", role: "t"}

      cycle(%{"t" => [0.0, 0.5, 1.0], "u" => [1.0, 2.0, 3.0]},
        node: node,
        started_at: @start,
        ended_at: DateTime.add(@start, 1)
      )

      win = AcquisitionData.time_window(source, nil, nil)
      assert win.values == [0.0, 0.5, 1.0]
    end
  end

  describe "xy_window/4" do
    test "returns index-paired [t_us, y, x], respects (from_us, to_us], log-axis filtering, and max budget" do
      node = generate(sec_node())
      source = %{sec_node_id: node.uuid, controller: "queue", x_role: "u", y_role: "i"}

      cycle(
        %{
          "t" => [0.0, 0.1, 0.2, 0.3],
          "u" => [-1.0, 0.2, 0.3, 0.4],
          "i" => [1.0, 0.0, 3.0, 4.0]
        },
        node: node,
        started_at: @start,
        ended_at: DateTime.add(@start, 1)
      )

      # Full cycle slice (from_us exclusive, to_us inclusive)
      rows = AcquisitionData.xy_window(source, @start_us - 1, @start_us + 200_000)

      assert rows == [
               [@start_us, 1.0, -1.0],
               [@start_us + 100_000, 0.0, 0.2],
               [@start_us + 200_000, 3.0, 0.3]
             ]

      # Log filtering: index 0 is y ("i"), index 1 is x ("u")
      pos_rows =
        AcquisitionData.xy_window(source, @start_us - 1, @start_us + 1_000_000, positive: [0, 1])

      assert pos_rows == [
               [@start_us + 200_000, 3.0, 0.3],
               [@start_us + 300_000, 4.0, 0.4]
             ]
    end

    test "reads open chunks and caps output size keeping first and last point" do
      node = generate(sec_node())
      source = %{sec_node_id: node.uuid, controller: "queue", x_role: "u", y_role: "i"}

      open =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          controller: "queue",
          started_at: @start,
          acquisition: 1_796_724_000.0,
          sample_count: 500,
          state: :open
        })

      t = Enum.map(0..499, &(&1 * 0.001))
      u = Enum.map(0..499, &(&1 * 1.0))
      i = Enum.map(0..499, &(&1 * 2.0))
      store_chunk(open.id, "t", 0, t)
      store_chunk(open.id, "u", 0, u)
      store_chunk(open.id, "i", 0, i)

      rows = AcquisitionData.xy_window(source, @start_us - 1, @start_us + 1_000_000, max: 50)
      assert length(rows) <= 50
      assert hd(rows) == [@start_us, 0.0, 0.0]
      assert List.last(rows) == [@start_us + 499_000, 998.0, 499.0]
    end
  end
end
