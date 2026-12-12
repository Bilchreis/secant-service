defmodule SecantService.PlotDB.AcquisitionWindowTest do
  use SecantService.DataCase, async: true

  alias SecantService.AcquisitionData.Decode
  alias SecantService.PlotDB
  alias SecantService.PlotDB.Window
  alias SecantService.SecNodes

  @t0 ~U[2026-12-08 10:00:00.000000Z]
  @t0_ms 1_796_724_000_000

  defp store_cycle(node, started_at, ended_at, channels) do
    count = channels |> Map.values() |> hd() |> length()

    cycle =
      SecNodes.record_acquisition_cycle!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        controller: "queue",
        started_at: started_at,
        ended_at: ended_at,
        sample_count: count,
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

  test "init_acquisition builds historical and live plots without envelopes or gaps and draws no parameter readings" do
    node = generate(sec_node())

    store_cycle(node, @t0, DateTime.add(@t0, 2), %{
      "t" => [0.0, 1.0, 2.0],
      "u" => [1.0, 2.0, 3.0]
    })

    source = %{
      sec_node_id: node.uuid,
      controller: "queue",
      role: "u",
      mode: :incremental,
      unit: "V"
    }

    hist = PlotDB.init_acquisition(source, :historical)
    assert hist.plottable == true
    assert hist.plot_type == :acquisition
    assert hist.acquisition_source == source
    assert PlotDB.drawn_params(hist, nil) == []
    assert hist.option.yAxis.name == "V"
    assert hist.option[:_windowFetch] == %{aggregated: false, bucket_ms: nil}
    refute Map.has_key?(hist.option, :_envelope)
    refute Map.has_key?(hist.option, :_gaps)
    [series] = hist.option.series
    assert series.sampling == false
    assert series.connectNulls == false
    assert series.data == [[@t0_ms, 1.0], [@t0_ms + 1_000, 2.0], [@t0_ms + 2_000, 3.0]]

    live = PlotDB.init_acquisition(source, :live)
    assert live.plot_type == :acquisition
    assert is_list(live.option[:_rangeButtons])
    refute Map.has_key?(live.option, :_gaps)
  end

  test "Window fetch_range, fetch_window, fetch_overview, and fetch_acquisition_replace serve acquisition data" do
    node = generate(sec_node())

    store_cycle(node, @t0, DateTime.add(@t0, 2), %{
      "t" => [0.0, 1.0, 2.0],
      "u" => [1.0, 2.0, 3.0]
    })

    c2_start = DateTime.add(@t0, 60)

    store_cycle(node, c2_start, DateTime.add(c2_start, 1), %{
      "t" => [0.0, 1.0],
      "u" => [10.0, 20.0]
    })

    source = %{
      sec_node_id: node.uuid,
      controller: "queue",
      role: "u",
      mode: :incremental,
      unit: "V"
    }

    plot = PlotDB.init_acquisition(source, :historical)

    overview = Window.fetch_overview(nil, plot, gen: 1)
    assert overview.envelopes == []
    assert overview.envelope == false
    assert overview.gen == 1
    assert [%{seriesIndex: 0, data: overview_data}] = overview.seriesUpdates

    assert overview_data == [
             [@t0_ms, 1.0],
             [@t0_ms + 1_000, 2.0],
             [@t0_ms + 2_000, 3.0],
             [@t0_ms + 2_001, nil],
             [@t0_ms + 60_000, 10.0],
             [@t0_ms + 61_000, 20.0]
           ]

    zoom = Window.fetch_window(nil, plot, @t0_ms, @t0_ms + 1_500, req: 2, gen: 1)
    assert zoom.envelopes == []
    assert zoom.req == 2
    assert zoom.seriesUpdates == [%{seriesIndex: 0, data: [[@t0_ms, 1.0], [@t0_ms + 1_000, 2.0]]}]

    range = Window.fetch_range(nil, plot, @t0_ms, @t0_ms + 2_000, 7)
    assert range.req == 7

    assert range.seriesUpdates == [
             %{
               seriesIndex: 0,
               data: [[@t0_ms, 1.0], [@t0_ms + 1_000, 2.0], [@t0_ms + 2_000, 3.0]]
             }
           ]

    live_rep = Window.fetch_acquisition_replace(source, @t0_ms + 50_000, nil)

    assert live_rep.seriesUpdates == [
             %{seriesIndex: 0, data: [[@t0_ms + 60_000, 10.0], [@t0_ms + 61_000, 20.0]]}
           ]
  end
end
