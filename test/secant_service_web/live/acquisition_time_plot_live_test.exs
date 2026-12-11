defmodule SecantServiceWeb.AcquisitionTimePlotLiveTest do
  @moduledoc """
  Time-series acquisition plots across the historical data browser, the live
  dashboard, and system view `sv_plot`: capability-aware defaults, fallback
  to `value`, `Acquisition | Value` toggling, cycle breaks without splicing
  idle `value` readings, zoomed detail, and live incremental chunk updates.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  alias SecantService.AcquisitionData.Decode
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantService.Topics
  alias SecantServiceWeb.DashboardLive.Index, as: DashboardIndex
  alias SecantServiceWeb.NodeBrowserLive.Index, as: BrowserIndex

  @t0 ~U[2026-12-08 10:00:00.000000Z]
  @t0_ms 1_796_724_000_000

  @matrix_1d %{
    "type" => "matrix",
    "elementtype" => "<f8",
    "names" => ["sample"],
    "maxlen" => [10_000_000]
  }

  @since_result %{
    "type" => "struct",
    "members" => %{"data" => @matrix_1d, "acquisition" => %{"type" => "double"}}
  }

  defp store_done_cycle(node, started_at, ended_at, channels) do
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

  defp store_chunk(cycle_id, role, start_idx, values, acq_id) do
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

  # Builds a recorded session in Postgres with an acquisition controller `queue`,
  # channels `queue_t` and `queue_u`, and a plain `temp` module.
  defp recorded_session(mode) do
    node = generate(sec_node(equipment_id: "potentiostat"))

    generate(
      sec_module(
        sec_node_id: node.uuid,
        name: "queue",
        interface_classes: ["AcquisitionController"],
        custom_properties: %{"acquisition_channels" => %{"t" => "queue_t", "u" => "queue_u"}}
      )
    )

    classes =
      if mode == :incremental,
        do: ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"],
        else: ["AcquisitionChannel", "Readable"]

    modules =
      for {role, unit} <- [{"t", "s"}, {"u", "V"}], into: %{} do
        mod =
          generate(
            sec_module(
              sec_node_id: node.uuid,
              name: "queue_#{role}",
              interface_classes: classes
            )
          )

        val =
          generate(
            parameter(
              module_id: mod.id,
              name: "value",
              datainfo: %{"type" => "double", "unit" => unit}
            )
          )

        Ash.create!(SecantService.SecNodes.Command, %{
          module_id: mod.id,
          name: "get_data",
          result: @matrix_1d
        })

        if mode == :incremental do
          Ash.create!(SecantService.SecNodes.Command, %{
            module_id: mod.id,
            name: "_get_data_since",
            argument: %{"type" => "int"},
            result: @since_result
          })
        end

        {role, %{module: mod, value: val}}
      end

    temp =
      generate(sec_module(sec_node_id: node.uuid, name: "temp", interface_classes: ["Readable"]))

    generate(
      parameter(
        module_id: temp.id,
        name: "value",
        datainfo: %{"type" => "double", "unit" => "K"}
      )
    )

    {node, modules}
  end

  # Builds a raw SECoP description for connecting a live node with a controller `queue`
  # and channels `queue_t` and `queue_u` (incremental or end-of-cycle).
  defp live_acq_description(node_id, mode) do
    classes =
      if mode == :incremental,
        do: ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"],
        else: ["AcquisitionChannel", "Readable"]

    channel_accessibles = fn unit ->
      base = %{
        value: %{datainfo: %{type: "double", unit: unit}, readonly: true},
        status: %{
          datainfo: %{type: "tuple", members: [%{type: "int"}, %{type: "string"}]},
          readonly: true
        },
        get_data: %{datainfo: %{type: "command", result: @matrix_1d}}
      }

      if mode == :incremental do
        Map.put(base, :_get_data_since, %{
          datainfo: %{type: "command", argument: %{type: "int"}, result: @since_result}
        })
      else
        base
      end
    end

    %{
      equipment_id: "acq-#{elem(node_id, 1)}",
      description: "test acquisition node",
      modules: %{
        queue: %{
          interface_classes: ["AcquisitionController"],
          acquisition_channels: %{t: "queue_t", u: "queue_u"},
          accessibles: %{
            status: %{
              datainfo: %{type: "tuple", members: [%{type: "int"}, %{type: "string"}]},
              readonly: true
            }
          }
        },
        queue_t: %{interface_classes: classes, accessibles: channel_accessibles.("s")},
        queue_u: %{interface_classes: classes, accessibles: channel_accessibles.("V")}
      }
    }
  end

  describe "historical data browser" do
    test "end-of-cycle channel defaults to Acquisition with cycle breaks (no idle value splicing) and toggles to Value" do
      {node, modules} = recorded_session(:end_of_cycle)

      # Cycle 1: 10:00:00..10:00:02; Cycle 2: 10:15:00..10:15:01
      store_done_cycle(node, @t0, DateTime.add(@t0, 2), %{
        "t" => [0.0, 1.0, 2.0],
        "u" => [1.0, 2.0, 3.0]
      })

      c2_start = DateTime.add(@t0, 900)

      store_done_cycle(node, c2_start, DateTime.add(c2_start, 1), %{
        "t" => [0.0, 1.0],
        "u" => [10.0, 20.0]
      })

      # Reduced `value` reading logged in the idle interval 10:05:00
      idle_ts = DateTime.add(@t0, 300)
      rows = [Storage.to_row(99.0, modules["u"].value, idle_ts, %{})]
      %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=queue_u")
      render_async(view, 2_000)

      plot_id = BrowserIndex.plot_id(node, "queue_u", nil)
      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="true"]))
      assert has_element?(view, ~s([id="#{plot_id}-source-value"][aria-pressed="false"]))

      # Initial chart data is Acquisition with nil break and no idle 99.0 value
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: option}, 2_000)
      [series] = option.series

      assert series.data == [
               [@t0_ms, 1.0],
               [@t0_ms + 1_000, 2.0],
               [@t0_ms + 2_000, 3.0],
               [@t0_ms + 2_001, nil],
               [@t0_ms + 900_000, 10.0],
               [@t0_ms + 901_000, 20.0]
             ]

      # Toggle to Value -> reloads parameter `value` readings (including idle 99.0)
      view |> element(~s([id="#{plot_id}-source-value"])) |> render_click()
      render_async(view, 2_000)

      assert has_element?(view, ~s([id="#{plot_id}-source-value"][aria-pressed="true"]))
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: val_option}, 2_000)
      [val_series] = val_option.series
      assert Enum.any?(val_series.data, fn [_ms, v] -> v == 99.0 end)
    end

    test "falls back to Value when no acquisition data exists yet, and hides toggle on non-acquisition modules" do
      {node, _modules} = recorded_session(:end_of_cycle)

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=queue_u")
      render_async(view, 2_000)

      plot_id = BrowserIndex.plot_id(node, "queue_u", nil)
      # Toggle is present, but Value is active because no acquisition data exists yet
      assert has_element?(view, ~s([id="#{plot_id}-source-value"][aria-pressed="true"]))
      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="false"]))

      # Plain module has no Acquisition/Value toggle
      {:ok, plain_view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=temp")
      render_async(plain_view, 2_000)
      plain_plot_id = BrowserIndex.plot_id(node, "temp", nil)
      refute has_element?(plain_view, ~s([id="data-source-#{plain_plot_id}"]))
    end
  end

  describe "live dashboard" do
    setup %{conn: conn} do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      node_id = unique_node_id()

      {:ok,
       conn: conn, node_id: node_id, path: "/dashboard?node=#{topic(node_id)}&module=queue_u"}
    end

    test "end-of-cycle channel plots value in live view with no toggle", %{
      conn: conn,
      node_id: node_id,
      path: path
    } do
      connect_node(node_id, live_acq_description(node_id, :end_of_cycle))
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      {:ok, view, _html} = live(conn, path)
      render_async(view, 2_000)

      node = SecNodes.get_sec_node!(uuid)
      plot_id = DashboardIndex.plot_id(node, "queue_u", nil)
      refute has_element?(view, ~s([id="data-source-#{plot_id}"]))
    end

    test "incremental channel defaults to Acquisition, refreshes on chunk broadcasts, and toggles to Value",
         %{conn: conn, node_id: node_id, path: path} do
      connect_node(node_id, live_acq_description(node_id, :incremental))
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      now = DateTime.utc_now()
      now_s = DateTime.to_unix(now, :microsecond) / 1_000_000
      now_ms = DateTime.to_unix(now, :millisecond)

      open =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: uuid,
          controller: "queue",
          started_at: DateTime.add(now, -5, :second),
          acquisition: now_s - 5.0,
          sample_count: 2,
          state: :open
        })

      store_chunk(open.id, "t", 0, [0.0, 1.0], now_s - 5.0)
      store_chunk(open.id, "u", 0, [1.5, 2.5], now_s - 5.0)

      {:ok, view, _html} = live(conn, path)
      render_async(view, 2_000)

      node = SecNodes.get_sec_node!(uuid)
      plot_id = DashboardIndex.plot_id(node, "queue_u", nil)

      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="true"]))
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: opt}, 2_000)
      assert [%{data: [[_, 1.5], [_, 2.5]]}] = opt.series

      # Append more chunks and broadcast acquisition_cycle update
      store_chunk(open.id, "t", 2, [2.0, 3.0], now_s - 5.0)
      store_chunk(open.id, "u", 2, [3.5, 4.5], now_s - 5.0)

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        Topics.acquisition_cycles(uuid),
        {:acquisition_cycle, uuid, open.id}
      )

      render_async(view, 2_000)

      assert_push_event(
        view,
        "replace-chart-data-" <> ^plot_id,
        %{seriesUpdates: [%{seriesIndex: 0, data: updated}]},
        2_000
      )

      assert Enum.map(updated, &Enum.at(&1, 1)) == [1.5, 2.5, 3.5, 4.5]

      # Toggle to Value -> switches to parameter readings and accepts live plot_data
      view |> element(~s([id="#{plot_id}-source-value"])) |> render_click()
      render_async(view, 2_000)

      assert has_element?(view, ~s([id="#{plot_id}-source-value"][aria-pressed="true"]))
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: _}, 2_000)

      send(view.pid, {:plot_data, [{"queue_u", "value", [[7.7, %{t: now_ms / 1000}]]}]})
      render(view)

      assert_push_event(
        view,
        "extend-chart-" <> ^plot_id,
        %{seriesUpdates: [%{seriesIndex: 0, data: [[_, 7.7]]}]},
        2_000
      )
    end

    test "incremental channel falls back to Value before first cycle and auto-switches when chunks arrive",
         %{conn: conn, node_id: node_id, path: path} do
      connect_node(node_id, live_acq_description(node_id, :incremental))
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      {:ok, view, _html} = live(conn, path)
      render_async(view, 2_000)

      node = SecNodes.get_sec_node!(uuid)
      plot_id = DashboardIndex.plot_id(node, "queue_u", nil)

      # Initially fell back to Value
      assert has_element?(view, ~s([id="#{plot_id}-source-value"][aria-pressed="true"]))
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: _}, 2_000)

      # First incremental cycle starts and stores chunks
      now = DateTime.utc_now()
      now_s = DateTime.to_unix(now, :microsecond) / 1_000_000

      open =
        SecNodes.record_acquisition_cycle!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: uuid,
          controller: "queue",
          started_at: DateTime.add(now, -2, :second),
          acquisition: now_s - 2.0,
          sample_count: 2,
          state: :open
        })

      store_chunk(open.id, "t", 0, [0.0, 1.0], now_s - 2.0)
      store_chunk(open.id, "u", 0, [4.0, 5.0], now_s - 2.0)

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        Topics.acquisition_cycles(uuid),
        {:acquisition_cycle, uuid, open.id}
      )

      render_async(view, 2_000)

      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="true"]))
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: opt}, 2_000)
      assert [%{data: [[_, 4.0], [_, 5.0]]}] = opt.series
    end
  end
end
