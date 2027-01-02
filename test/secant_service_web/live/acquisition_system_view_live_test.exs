defmodule SecantServiceWeb.AcquisitionSystemViewLiveTest do
  @moduledoc """
  End-to-end LiveView tests for acquisition-backed `sv_plot` and `sv_xy_plot`
  in both live (`SystemsLive.Show`) and historical (`NodeBrowserLive.System`)
  system views.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  alias SecantService.AcquisitionData.Decode
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantService.Topics
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.AcqPlots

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

  setup do
    put_env(:xy_plot_passing_ms, 0)
    put_env(:systems, [AcqPlots])
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
    :ok
  end

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)
  defp ms(iso), do: DateTime.to_unix(at(iso), :millisecond)

  defp sys(view), do: :sys.get_state(view.pid).socket.assigns.sys

  defp xy_ready(view, id) do
    view |> with_target("#" <> id) |> render_hook("xy-ready", %{})
    assert_push_event(view, "xy-data-" <> ^id, data, 2_000)
    data
  end

  defp points(%{series: series}), do: Enum.flat_map(series, & &1.points)

  # what the browser draws for the time `at` of the points it was given
  defp shown(%{series: series, recorded: recorded}, at) do
    assert recorded.from <= at and at <= recorded.to
    since = if recorded.window, do: at - recorded.window - recorded.origin, else: -1

    for %{points: points} <- series,
        [x, y, t] <- points,
        t > since and t <= at - recorded.origin,
        do: [x, y]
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

  defp live_acq_system_description(node_id, mode, controller_accessibles \\ %{}) do
    classes =
      if mode == :incremental,
        do: ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"],
        else: ["AcquisitionChannel", "Readable"]

    channel_accessibles = fn unit ->
      base = %{
        value: %{datainfo: %{type: "double", unit: unit}, readonly: true},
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
      equipment_id: "acq-sv-#{elem(node_id, 1)}",
      description: "test acquisition system",
      systems: %{
        acq1: %{
          system: "AcqPlots:0",
          modules: %{u: "queue_u", i: "queue_i", other: "plain_other"}
        }
      },
      modules: %{
        queue: %{
          interface_classes: ["AcquisitionController"],
          acquisition_channels: %{t: "queue_t", u: "queue_u", i: "queue_i"},
          accessibles: controller_accessibles
        },
        queue_t: %{interface_classes: classes, accessibles: channel_accessibles.("s")},
        queue_u: %{interface_classes: classes, accessibles: channel_accessibles.("V")},
        queue_i: %{interface_classes: classes, accessibles: channel_accessibles.("A")},
        plain_other: %{
          interface_classes: ["Readable"],
          accessibles: %{value: %{datainfo: %{type: "double", unit: "K"}, readonly: true}}
        }
      }
    }
  end

  defp historical_acq_session do
    node =
      generate(
        sec_node(
          equipment_id: "potentiostat-hist",
          custom_properties: %{
            "systems" => %{
              "acq1" => %{
                "system" => "AcqPlots:0",
                "modules" => %{"u" => "queue_u", "i" => "queue_i", "other" => "plain_other"}
              }
            }
          }
        )
      )

    queue =
      generate(
        sec_module(
          sec_node_id: node.uuid,
          name: "queue",
          interface_classes: ["AcquisitionController"],
          custom_properties: %{
            "acquisition_channels" => %{"t" => "queue_t", "u" => "queue_u", "i" => "queue_i"}
          }
        )
      )

    generate(
      parameter(
        module_id: queue.id,
        name: "status",
        datainfo: %{"type" => "tuple", "members" => [%{"type" => "int"}, %{"type" => "string"}]}
      )
    )

    params =
      for {role, unit} <- [{"t", "s"}, {"u", "V"}, {"i", "A"}], into: %{} do
        mod =
          generate(
            sec_module(
              sec_node_id: node.uuid,
              name: "queue_#{role}",
              interface_classes: ["AcquisitionChannel", "Readable"]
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

        {role, val}
      end

    other =
      generate(
        sec_module(sec_node_id: node.uuid, name: "plain_other", interface_classes: ["Readable"])
      )

    other_val =
      generate(
        parameter(
          module_id: other.id,
          name: "value",
          datainfo: %{"type" => "double", "unit" => "K"}
        )
      )

    # Reduced parameter readings at 10:00:00 (distinct values from acquisition buffer)
    t0 = at("2026-03-02T10:00:00Z")

    rows = [
      Storage.to_row(9.9, params["u"], t0, %{}),
      Storage.to_row(8.8, params["i"], t0, %{}),
      Storage.to_row(300.0, other_val, t0, %{})
    ]

    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    # Acquisition cycle 10:00:00 .. 10:00:40
    store_done_cycle(node, t0, DateTime.add(t0, 40), %{
      "t" => [0.0, 10.0, 20.0, 30.0, 40.0],
      "u" => [0.1, 0.2, 0.3, 0.4, 0.5],
      "i" => [1.0, 2.0, 3.0, 4.0, 5.0]
    })

    record_span!(node, t0, DateTime.add(t0, 60))
    node
  end

  describe "live system view" do
    test "incremental sv_plot and sv_xy_plot default to Acquisition, refresh on chunk broadcasts with keep: true, and cross-controller stays on Value",
         %{conn: conn} do
      node_id = unique_node_id()
      connect_node(node_id, live_acq_system_description(node_id, :incremental))
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      now = DateTime.utc_now()
      now_s = DateTime.to_unix(now, :microsecond) / 1_000_000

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
      store_chunk(open.id, "u", 0, [0.1, 0.2], now_s - 5.0)
      store_chunk(open.id, "i", 0, [1.0, 2.0], now_s - 5.0)

      {:ok, view, _html} = live(conn, ~p"/systems/#{topic(node_id)}/acq1")
      render_async(view, 2_000)

      sv = sys(view)
      plot_id = Widgets.plot_id(uuid, "u")
      xy_id = Widgets.xy_plot_id(sv, "u", "i")
      cross_id = Widgets.xy_plot_id(sv, "u", "other")

      # sv_plot and same-controller sv_xy_plot both default to Acquisition
      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="true"]))
      assert has_element?(view, ~s([id="#{xy_id}-source-acquisition"][aria-pressed="true"]))
      # cross-controller sv_xy_plot has no toggle
      refute has_element?(view, ~s([id="data-source-#{cross_id}"]))

      # Initial xy-data has index-paired acquisition points from chunks
      data = xy_ready(view, xy_id)
      assert data.keep == false
      assert points(data) == [[0.1, 1.0], [0.2, 2.0]]

      # More chunks arrive and broadcast fires -> both sv_plot and sv_xy_plot update live
      store_chunk(open.id, "t", 2, [2.0], now_s - 5.0)
      store_chunk(open.id, "u", 2, [0.3], now_s - 5.0)
      store_chunk(open.id, "i", 2, [3.0], now_s - 5.0)

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        Topics.acquisition_cycles(uuid),
        {:acquisition_cycle, uuid, open.id}
      )

      render_async(view, 2_000)

      assert_push_event(
        view,
        "replace-chart-data-" <> ^plot_id,
        %{seriesUpdates: [%{seriesIndex: 0, data: updated_u}]},
        2_000
      )

      assert Enum.map(updated_u, &Enum.at(&1, 1)) == [0.1, 0.2, 0.3]

      assert_push_event(view, "xy-data-" <> ^xy_id, refreshed, 2_000)
      assert refreshed.keep == true
      assert points(refreshed) == [[0.1, 1.0], [0.2, 2.0], [0.3, 3.0]]

      # Toggle sv_xy_plot to Value -> switches to parameter readings and takes live reports
      view |> element(~s([id="#{xy_id}-source-value"])) |> render_click()
      render_async(view, 2_000)

      assert has_element?(view, ~s([id="#{xy_id}-source-value"][aria-pressed="true"]))
      assert_push_event(view, "xy-data-" <> ^xy_id, %{keep: false, series: []}, 2_000)

      t_live = System.os_time(:microsecond) / 1_000_000

      send(
        view.pid,
        {:plot_data, {node_id, uuid},
         [
           {"queue_u", "value", [[5.5, %{t: t_live}]]},
           {"queue_i", "value", [[6.6, %{t: t_live}]]}
         ]}
      )

      render(view)
      assert_push_event(view, "xy-add-" <> ^xy_id, %{series: [%{points: [[5.5, 6.6]]}]}, 2_000)
    end

    test "in a system over two nodes, a cycle goes to the plots of its node", %{conn: conn} do
      [a, b] = [unique_node_id(), unique_node_id()]

      # both have the modules; A provides `u` and `i`, B only `other`
      [uuid_a, uuid_b] =
        for {id, roles} <- [{a, %{u: "queue_u", i: "queue_i"}}, {b, %{other: "queue_u"}}] do
          raw = live_acq_system_description(id, :incremental)
          systems = %{acq_shared: %{raw.systems.acq1 | modules: roles}}
          connect_node(id, %{raw | systems: systems})
          assert_receive {:node_services_ready, ^id, uuid}, 5_000
          uuid
        end

      eventually(fn ->
        Enum.any?(SecantServiceWeb.DistributedSystems.list(), &(length(&1.contributors) == 2))
      end)

      now = DateTime.utc_now()
      now_s = DateTime.to_unix(now, :microsecond) / 1_000_000

      cycles =
        for uuid <- [uuid_a, uuid_b], into: %{} do
          cycle =
            SecNodes.record_acquisition_cycle!(%{
              id: Ecto.UUID.generate(),
              sec_node_id: uuid,
              controller: "queue",
              started_at: DateTime.add(now, -5, :second),
              acquisition: now_s - 5.0,
              sample_count: 2,
              state: :open
            })

          store_chunk(cycle.id, "t", 0, [0.0, 1.0], now_s - 5.0)
          store_chunk(cycle.id, "u", 0, [0.1, 0.2], now_s - 5.0)
          store_chunk(cycle.id, "i", 0, [1.0, 2.0], now_s - 5.0)
          {uuid, cycle.id}
        end

      # A is slow while the page opens: its plots are those of an acquisition all the same
      [{slow, _}] = Registry.lookup(Registry.NodeValues, a)
      :sys.suspend(slow)
      {:ok, view, _html} = live(conn, ~p"/distributed/acq_shared")
      :sys.resume(slow)
      render_async(view, 6_000)
      plot_id = Widgets.plot_id(uuid_a, "u")
      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="true"]))

      broadcast = fn uuid ->
        Phoenix.PubSub.broadcast(
          SecantService.PubSub,
          Topics.acquisition_cycles(uuid),
          {:acquisition_cycle, uuid, cycles[uuid]}
        )

        render_async(view, 2_000)
      end

      xy_id = Widgets.xy_plot_id(sys(view), "u", "i")
      assert points(xy_ready(view, xy_id)) == [[0.1, 1.0], [0.2, 2.0]]

      broadcast.(uuid_b)
      refute_push_event(view, "replace-chart-data-" <> plot_id, _, 50)
      refute_push_event(view, "xy-data-" <> xy_id, _, 50)

      store_chunk(cycles[uuid_a], "t", 2, [2.0], now_s - 5.0)
      store_chunk(cycles[uuid_a], "u", 2, [0.3], now_s - 5.0)
      store_chunk(cycles[uuid_a], "i", 2, [3.0], now_s - 5.0)
      broadcast.(uuid_a)

      assert_push_event(
        view,
        "replace-chart-data-" <> ^plot_id,
        %{seriesUpdates: [%{seriesIndex: 0, data: data}]},
        2_000
      )

      assert Enum.map(data, &Enum.at(&1, 1)) == [0.1, 0.2, 0.3]
      assert_push_event(view, "xy-data-" <> ^xy_id, refreshed, 2_000)
      assert points(refreshed) == [[0.1, 1.0], [0.2, 2.0], [0.3, 3.0]]
    end

    test "end-of-cycle controller in live system view shows no toggle on sv_plot or sv_xy_plot",
         %{
           conn: conn
         } do
      node_id = unique_node_id()
      connect_node(node_id, live_acq_system_description(node_id, :end_of_cycle))
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      {:ok, view, _html} = live(conn, ~p"/systems/#{topic(node_id)}/acq1")
      render_async(view, 2_000)

      sv = sys(view)
      plot_id = Widgets.plot_id(uuid, "u")
      xy_id = Widgets.xy_plot_id(sv, "u", "i")

      refute has_element?(view, ~s([id="data-source-#{plot_id}"]))
      refute has_element?(view, ~s([id="data-source-#{xy_id}"]))
    end

    test "a channel's sv_plot carries the controller's activity, stepped live", %{conn: conn} do
      node_id = unique_node_id()

      status = %{
        datainfo: %{type: "tuple", members: [%{type: "int", min: 0, max: 999}, %{type: "string"}]},
        readonly: true
      }

      description = live_acq_system_description(node_id, :end_of_cycle, %{status: status})
      connect_node(node_id, description)
      assert_receive {:node_services_ready, ^node_id, uuid}, 5_000

      {:ok, view, _html} = live(conn, ~p"/systems/#{topic(node_id)}/acq1")
      render_async(view, 2_000)

      plot_id = Widgets.plot_id(uuid, "u")
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: option}, 2_000)
      # the node's first status may have been read before the plot loaded
      assert %{entries: entries, controller: "queue"} = option._activity
      assert Enum.all?(entries, &match?([_, nil, "idle", nil], &1))

      t = System.os_time(:millisecond) / 1000
      t_ms = trunc(t * 1000)
      send_value_update(node_id, "queue", "status", [[300, "acquiring"], %{t: t}])
      SecantService.PlotCache.flush(node_id)
      render(view)

      assert_push_event(
        view,
        "activity-chart-" <> ^plot_id,
        %{closed: closed, open: [^t_ms, nil, "acq", nil]},
        2_000
      )

      # that first status, if loaded, ends where acquiring starts
      assert closed == nil or match?([_, ^t_ms, "idle", nil], closed)
    end
  end

  describe "historical system view" do
    test "end-of-cycle sv_plot and sv_xy_plot default to Acquisition, follow timeline cursor, and toggle to Value" do
      node = historical_acq_session()
      path = "/browse/node/#{node.uuid}/systems/acq1?at=2026-03-02T10:00:25Z"
      {:ok, view, _html} = live(build_conn(), path)
      render_async(view, 2_000)

      sv = sys(view)
      plot_id = Widgets.plot_id(node.uuid, "u")
      xy_id = Widgets.xy_plot_id(sv, "u", "i")
      cross_id = Widgets.xy_plot_id(sv, "u", "other")

      assert has_element?(view, ~s([id="#{plot_id}-source-acquisition"][aria-pressed="true"]))
      assert has_element?(view, ~s([id="#{xy_id}-source-acquisition"][aria-pressed="true"]))
      refute has_element?(view, ~s([id="data-source-#{cross_id}"]))

      # the channel's plot carries its controller's activity strip
      assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: option}, 2_000)
      assert %{controller: "queue", entries: _} = option._activity

      # At 10:00:25, only samples at t=0, 10, 20 are shown
      data = xy_ready(view, xy_id)
      assert shown(data, ms("2026-03-02T10:00:25Z")) == [[0.1, 1.0], [0.2, 2.0], [0.3, 3.0]]

      # Scrubbing to 10:00:45 includes all 5 samples, which the browser has
      t45 = ms("2026-03-02T10:00:45Z")
      render_hook(view, "scrub", %{"at" => t45})
      assert_push_event(view, "sv-cursor", %{at: ^t45}, 2_000)
      render_async(view, 2_000)

      assert shown(data, t45) == [[0.1, 1.0], [0.2, 2.0], [0.3, 3.0], [0.4, 4.0], [0.5, 5.0]]
      event = "xy-data-" <> xy_id
      %{proxy: {ref, _topic, _}} = view
      refute_receive {^ref, {:push_event, ^event, _}}

      # Toggling sv_xy_plot to Value shows the reduced parameter reading (9.9, 8.8)
      view |> element(~s([id="#{xy_id}-source-value"])) |> render_click()
      render_async(view, 2_000)

      assert has_element?(view, ~s([id="#{xy_id}-source-value"][aria-pressed="true"]))
      assert_push_event(view, "xy-data-" <> ^xy_id, val_data, 2_000)
      assert shown(val_data, t45) == [[9.9, 8.8]]
    end
  end
end
