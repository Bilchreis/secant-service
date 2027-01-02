defmodule SecantServiceWeb.NodeBrowserLiveTest do
  use SecantServiceWeb.ConnCase, async: false

  # A plot loads in an async task that queries the database; the default
  # 100 ms isn't enough on a busy machine.
  @async_timeout 2_000

  test "the node header links to the NeXus export of the node" do
    node = generate(sec_node(equipment_id: "test cryo", description: "test cryostat"))

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, ~s(#nexus-export[href="/export/node/#{node.uuid}"][download]))
  end

  test "the node header links to the ophyd class of a node with a description" do
    for {message, raw} <- [{%{"modules" => %{}}, nil}, {nil, ~s({"modules": {}})}] do
      node = generate(sec_node(describe_message: message, describe_message_raw: raw))
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
      path = "/export/node/#{node.uuid}/ophyd"
      assert has_element?(view, ~s(#ophyd-class[href="#{path}"][download]))
    end

    without = generate(sec_node(describe_message: nil, describe_message_raw: nil))
    {:ok, view, _html} = live(build_conn(), "/browse/node/#{without.uuid}")
    refute has_element?(view, "#ophyd-class")
  end

  test "stays open when the node is closed" do
    node = generate(sec_node(equipment_id: "closed"))
    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    for message <- [{:node_services_stopped, node.node_id}, {:node_closed, node.node_id}],
        do:
          Phoenix.PubSub.broadcast(
            SecantService.PubSub,
            SecantService.Topics.node_services(),
            message
          )

    assert has_element?(view, "#nexus-export")
  end

  test "without a module in the address, the first module with a value to plot is shown" do
    node = generate(sec_node(equipment_id: "default module"))

    io =
      generate(sec_module(sec_node_id: node.uuid, name: "aa_io", interface_classes: ["Readable"]))

    generate(parameter(module_id: io.id, name: "timeout"))

    temp =
      generate(
        sec_module(sec_node_id: node.uuid, name: "bb_temp", interface_classes: ["Readable"])
      )

    generate(parameter(module_id: temp.id))

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, ~s(#rail-bb_temp[aria-current="true"]))
    refute has_element?(view, ~s(#rail-aa_io[aria-current="true"]))
  end

  test "a stored node links its cfg file, a module its class, and other URL properties" do
    cfg = "https://codebase.helmholtz.cloud/hzb/secop/demo/-/blob/v1/frappy-cfg/a%20b_cfg.py"
    class = "https://github.com/SampleEnvironment/frappy/blob/v0.20/frappy/io.py#L40"

    node =
      generate(sec_node(equipment_id: "linked node", custom_properties: %{"_cfg_url" => cfg}))

    generate(
      sec_module(
        sec_node_id: node.uuid,
        name: "io",
        implementation: "frappy.io.StringIO",
        custom_properties: %{
          "_implementation_url" => %{"url" => class, "state" => "dirty"},
          "_manual" => "https://example.org/manual"
        }
      )
    )

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=io")

    # a bare URL, as nodebook declared it before the state
    assert has_element?(view, ~s(#cfg-url-0[href="#{cfg}"]), "a b_cfg.py")
    refute has_element?(view, "#cfg-urls .badge")
    assert has_element?(view, "#module-implementation .badge", "dirty")
    assert has_element?(view, ~s(#implementation-url[href="#{class}"]), "frappy.io.StringIO")
    assert has_element?(view, ~s(a[href="https://example.org/manual"][target="_blank"]))
    # files on GitHub and GitLab are marked with the logo of the forge
    assert has_element?(view, ~s(#cfg-url-0 svg[aria-label="GitLab"]))
    assert has_element?(view, ~s(#implementation-url svg[aria-label="GitHub"]))
    refute has_element?(view, ~s(a[href="https://example.org/manual"] svg[aria-label]))
  end

  test "a node whose SECoP check is still running shows it, then the result" do
    node = generate(sec_node(equipment_id: "fresh node"))

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, "#secop-check", "Checking SECoP conformance")

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.secop_checks(),
      {:secop_check, node.uuid, %{"version" => "1.0", "result" => []}}
    )

    assert has_element?(view, "#secop-check", "SECoP check passed")
  end

  test "a stored proxy module is marked and names its origin as text" do
    node = generate(sec_node(equipment_id: "proxy rack"))

    generate(
      sec_module(
        sec_node_id: node.uuid,
        name: "cryo_p",
        custom_properties: %{"_origin" => %{"equipment_id" => "rack1", "module" => "cryo"}}
      )
    )

    generate(sec_module(sec_node_id: node.uuid, name: "heater"))

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=cryo_p")

    assert has_element?(view, "#history-panel #proxy-badge")
    assert has_element?(view, "#proxy-origin", "cryo")
    assert has_element?(view, "#proxy-origin", "rack1")
    refute has_element?(view, "#proxy-origin-link")
    refute has_element?(view, "#proxy-origin-disconnected")

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=heater")

    refute has_element?(view, "#proxy-badge")
    refute has_element?(view, "#proxy-origin")
  end

  describe "historical plot envelopes" do
    @double %{"type" => "double", "unit" => "K"}

    # a node with a Drivable module, its page open on that module's plot
    defp drivable_plot do
      node = generate(sec_node(equipment_id: "envelope cryo"))

      module =
        generate(
          sec_module(sec_node_id: node.uuid, name: "temp", interface_classes: ["Drivable"])
        )

      for name <- ["value", "target"],
          do: generate(parameter(name: name, datainfo: @double, module_id: module.id))

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=temp")
      render_async(view, @async_timeout)

      id = "hplot:#{node.uuid}:temp:module"
      {view, id, with_target(view, ~s([id="history-#{id}"]))}
    end

    test "a window fetch echoes its generation and the envelope it applied" do
      {view, id, chart} = drivable_plot()
      assert has_element?(view, ~s([id="envelope-toggle-#{id}"][phx-update="ignore"]))

      render_hook(chart, "fetch-chart-window", %{
        "from" => 0,
        "to" => 1_000,
        "req" => 1,
        "gen" => 3,
        "envelope" => true
      })

      render_async(view, @async_timeout)

      assert_push_event(view, "window-chart-data-" <> ^id, %{
        gen: 3,
        envelope: true,
        envelopes: []
      })

      render_hook(chart, "fetch-chart-window", %{
        "from" => 0,
        "to" => 1_000,
        "req" => 2,
        "gen" => 4,
        "envelope" => "yes"
      })

      render_async(view, @async_timeout)
      assert_push_event(view, "window-chart-data-" <> ^id, %{gen: 4, envelope: false})
    end

    test "an overview reload runs beside a window fetch, and both answer" do
      {view, id, chart} = drivable_plot()

      render_hook(chart, "fetch-chart-overview", %{"gen" => 5, "envelope" => true})

      render_hook(chart, "fetch-chart-window", %{
        "from" => 0,
        "to" => 1_000,
        "req" => 1,
        "gen" => 5,
        "envelope" => true
      })

      render_async(view, @async_timeout)

      assert_push_event(view, "overview-chart-data-" <> ^id, %{
        gen: 5,
        envelope: true,
        envelopes: [],
        seriesUpdates: _
      })

      assert_push_event(view, "window-chart-data-" <> ^id, %{gen: 5})
    end

    test "window and overview replies carry the session's gaps" do
      {view, id, chart} = drivable_plot()
      [node] = Ash.read!(SecantService.SecNodes.SecNode)
      t = fn s -> DateTime.from_unix!(1_000_000 + s, :second) end

      for {from, to} <- [{0, 100}, {400, 500}] do
        SecantService.SecNodes.record_span!(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          started_at: t.(from),
          alive_until: t.(to),
          ended_at: t.(to),
          end_reason: :disconnected
        })
      end

      gap = [(1_000_000 + 100) * 1000, (1_000_000 + 400) * 1000, "disconnected"]

      render_hook(chart, "fetch-chart-window", %{
        "from" => 1_000_000_000,
        "to" => 1_000_600_000,
        "req" => 1,
        "gen" => 1,
        "envelope" => false
      })

      render_async(view, @async_timeout)

      assert_push_event(view, "window-chart-data-" <> ^id, %{
        gaps: [^gap, [_, nil, "disconnected"]]
      })

      render_hook(chart, "fetch-chart-overview", %{"gen" => 2, "envelope" => false})
      render_async(view, @async_timeout)

      assert_push_event(view, "overview-chart-data-" <> ^id, %{
        gaps: [^gap, [_, nil, "disconnected"]]
      })
    end

    test "an array plot's window reply takes its resolution from the drawn value alone" do
      alias SecantService.SecNodes.Reading.Storage

      node = generate(sec_node(equipment_id: "array cryo"))

      module =
        generate(
          sec_module(sec_node_id: node.uuid, name: "spec", interface_classes: ["Drivable"])
        )

      array = %{"type" => "array", "maxlen" => 10, "members" => %{"type" => "double"}}
      value = generate(parameter(name: "value", datainfo: array, module_id: module.id))
      target = generate(parameter(name: "target", datainfo: @double, module_id: module.id))
      t = fn s -> DateTime.from_unix!(1_000_000 + s, :second) end

      # few array readings, many target ones: the target alone would be thinned
      rows =
        for(i <- 0..9, do: Storage.to_row([i * 1.0, 1.0], value, t.(i * 10), %{})) ++
          for(i <- 0..4999, do: Storage.to_row(i * 1.0, target, t.(i), %{}))

      %Ash.BulkResult{status: :success} = SecantService.SecNodes.insert_readings(rows)

      SecantService.SecNodes.record_span!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        started_at: t.(0),
        alive_until: t.(30),
        ended_at: t.(30),
        end_reason: :disconnected
      })

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=spec")
      render_async(view, @async_timeout)
      id = "hplot:#{node.uuid}:spec:module"
      chart = with_target(view, ~s([id="history-#{id}"]))

      render_hook(chart, "fetch-chart-window", %{
        "from" => 1_000_000_000,
        "to" => 1_005_000_000,
        "req" => 1,
        "gen" => 1,
        "envelope" => false
      })

      render_async(view, @async_timeout)

      assert_push_event(view, "window-chart-data-" <> ^id, %{
        aggregated: false,
        gaps: [[_, nil, "disconnected"]]
      })
    end
  end

  describe "system module plots" do
    alias SecantService.SecNodes.Reading.Storage
    alias SecantServiceWeb.TestSystems

    @mfc %{
      "type" => "struct",
      "members" => %{
        "composition" => %{
          "type" => "array",
          "maxlen" => 4,
          "members" => %{"type" => "double", "unit" => "%"}
        },
        "gas_list" => %{"type" => "array", "maxlen" => 4, "members" => %{"type" => "string"}},
        "total_flow" => %{"type" => "double", "unit" => "ml/min"}
      }
    }
    @spectrum %{"type" => "array", "maxlen" => 100, "members" => %{"type" => "double"}}

    setup do
      previous = Application.get_env(:secant_service, :systems)
      on_exit(fn -> Application.put_env(:secant_service, :systems, previous) end)

      Application.put_env(:secant_service, :systems, [
        TestSystems.MfcGroup,
        TestSystems.MassSpec,
        TestSystems.MissingMass
      ])

      :ok
    end

    # a recorded node whose module `name` has `params` and is bound as role
    # `role` of a `system` entry; `readings` per parameter, a second apart
    defp recorded(name, system, role, params, readings) do
      systems = %{"sys" => %{"system" => system, "modules" => %{role => name}}}

      node =
        generate(
          sec_node(equipment_id: "sys #{name}", custom_properties: %{"systems" => systems})
        )

      module =
        generate(sec_module(sec_node_id: node.uuid, name: name, interface_classes: ["Readable"]))

      params =
        Map.new(params, fn {pname, datainfo} ->
          {pname, generate(parameter(name: pname, datainfo: datainfo, module_id: module.id))}
        end)

      t = fn s -> DateTime.from_unix!(1_000_000 + s, :second) end

      rows =
        for {pname, values} <- readings,
            {value, i} <- Enum.with_index(values),
            do: Storage.to_row(value, params[pname], t.(i), %{})

      if rows != [],
        do: %Ash.BulkResult{status: :success} = SecantService.SecNodes.insert_readings(rows)

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=#{name}")
      render_async(view, @async_timeout)
      id = "hplot:#{node.uuid}:#{name}:module"
      {view, id, with_target(view, ~s([id="history-#{id}"]))}
    end

    defp mfc(gases),
      do: %{"composition" => [10.0, 20.0, 30.0, 40.0], "gas_list" => gases, "total_flow" => 2.0}

    test "the stored session's module plot draws the role's traces, through every fetch" do
      {view, id, chart} =
        recorded("mfc", "MfcGroup:0", "group", [{"value", @mfc}], %{
          "value" => [mfc(["N2", "H2", "CO", "O2"]), mfc(["N2", "H2", "CO", "O2"])]
        })

      assert has_element?(view, "#system-membership-sys", "group")

      assert_push_event(view, "echarts-data-" <> ^id, %{option: option})
      assert Enum.map(option.series, & &1.name) |> length() == 5
      assert Enum.map(option.series, &Map.get(&1, :_label)) == ["N2", "H2", "CO", "O2", nil]

      window = %{"from" => 1_000_000_000, "to" => 1_000_010_000, "req" => 1, "gen" => 1}
      render_hook(chart, "fetch-chart-window", Map.put(window, "envelope", false))
      render_async(view, @async_timeout)
      assert_push_event(view, "window-chart-data-" <> ^id, %{seriesUpdates: updates})
      assert Enum.map(updates, & &1.seriesIndex) == [0, 1, 2, 3, 4]

      render_hook(chart, "fetch-chart-overview", %{"gen" => 2, "envelope" => false})
      render_async(view, @async_timeout)
      assert_push_event(view, "overview-chart-data-" <> ^id, %{seriesUpdates: updates})
      assert length(updates) == 5

      render_hook(chart, "fetch-chart-range", %{"from" => nil, "to" => 1_000_010_000, "req" => 3})
      render_async(view, @async_timeout)
      assert_push_event(view, "prepend-chart-data-" <> ^id, %{seriesUpdates: updates})
      assert length(updates) == 5
    end

    test "a mass spectrum channel's heatmap carries its controller's activity, through every fetch" do
      systems = %{"sys" => %{"system" => "MassSpec:0", "modules" => %{"spectrometer" => "ms"}}}

      node =
        generate(sec_node(equipment_id: "sys ms acq", custom_properties: %{"systems" => systems}))

      ctl =
        generate(
          sec_module(
            sec_node_id: node.uuid,
            name: "ctl",
            interface_classes: ["AcquisitionController"],
            custom_properties: %{"acquisition_channels" => %{"spectrum" => "ms"}}
          )
        )

      status_info = %{"type" => "tuple", "members" => [%{"type" => "int"}, %{"type" => "string"}]}
      status = generate(parameter(name: "status", datainfo: status_info, module_id: ctl.id))

      ms =
        generate(
          sec_module(
            sec_node_id: node.uuid,
            name: "ms",
            interface_classes: ["AcquisitionChannel", "Readable"]
          )
        )

      value = generate(parameter(name: "value", datainfo: @spectrum, module_id: ms.id))
      mass = generate(parameter(name: "_mass", datainfo: @spectrum, module_id: ms.id))

      # within the current hour: only raw readings are read in the test database
      now = DateTime.utc_now() |> DateTime.truncate(:millisecond)
      t = &DateTime.add(now, &1, :second)

      rows = [
        Storage.to_row([1.0, 2.0, 28.0], mass, t.(-100), %{}),
        Storage.to_row([0.1, 0.2, 0.3], value, t.(-100), %{}),
        Storage.to_row([100, "idle"], status, t.(-100), %{}),
        Storage.to_row([300, "single shot"], status, t.(-80), %{}),
        Storage.to_row([0.2, 0.3, 0.4], value, t.(-78), %{}),
        Storage.to_row([100, "idle"], status, t.(-76), %{})
      ]

      %Ash.BulkResult{status: :success} = SecantService.SecNodes.insert_readings(rows)

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}?module=ms")
      render_async(view, @async_timeout)
      id = "hplot:#{node.uuid}:ms:module"
      chart = with_target(view, ~s([id="history-#{id}"]))

      shot = [DateTime.to_unix(t.(-80), :millisecond), DateTime.to_unix(t.(-76), :millisecond)]
      [shot_start, shot_end] = shot

      assert_push_event(view, "echarts-data-" <> ^id, %{option: option})
      assert option._indexLabels == ["m/z 1", "m/z 2", "m/z 28"]
      assert %{controller: "ctl", entries: entries} = option._activity
      assert [shot_start, shot_end, "acq", nil] in entries

      window = %{"from" => shot_start - 5_000, "to" => shot_end + 5_000, "req" => 1, "gen" => 1}
      render_hook(chart, "fetch-chart-window", Map.put(window, "envelope", false))
      render_async(view, @async_timeout)
      assert_push_event(view, "window-chart-data-" <> ^id, %{activity: %{entries: entries}})
      assert [shot_start, shot_end, "acq", nil] in entries

      render_hook(chart, "fetch-chart-overview", %{"gen" => 2, "envelope" => false})
      render_async(view, @async_timeout)
      assert_push_event(view, "overview-chart-data-" <> ^id, %{activity: %{entries: entries}})
      assert [shot_start, shot_end, "acq", nil] in entries

      render_hook(chart, "fetch-activity-window", Map.put(window, "req", 4))
      render_async(view, @async_timeout)

      assert_push_event(view, "activity-window-" <> ^id, %{
        req: 4,
        activity: %{aggregated: false, entries: entries}
      })

      assert [shot_start, shot_end, "acq", nil] in entries
    end

    test "a mass spectrum's heatmap index is labelled by mass" do
      {view, id, _chart} =
        recorded(
          "ms",
          "MassSpec:0",
          "spectrometer",
          [{"value", @spectrum}, {"_mass", @spectrum}],
          %{
            "value" => [[0.1, 0.2, 0.3]],
            "_mass" => [[1.0, 2.0, 28.0]]
          }
        )

      assert_push_event(view, "echarts-data-" <> ^id, %{option: option})
      assert option._indexLabels == ["m/z 1", "m/z 2", "m/z 28"]
    end

    test "a module whose value can't be plotted shows its table, with or without a role" do
      string = %{"type" => "string"}

      {view, id, _chart} =
        recorded(
          "strmod",
          "MissingMass:0",
          "spectrometer",
          [{"value", string}, {"spectrum", @spectrum}, {"_mass", @spectrum}],
          %{"_mass" => [[1.0, 2.0]], "value" => ["a"]}
        )

      # the role's only trace picks a mass that isn't there: the table,
      # loaded after the plot came back empty
      render_async(view, @async_timeout)
      assert has_element?(view, ~s([id="#{id}-table-wrap"]))
      cell = ~s([id="#{id}-table-wrap"] time[data-precision=microsecond])
      assert has_element?(view, cell, "12.01.1970 13:46:40.000000 UTC")

      {view, id, _chart} =
        recorded("plain", "Unknown:0", "x", [{"value", string}], %{"value" => ["a"]})

      assert has_element?(view, ~s([id="#{id}-table-wrap"]))
    end
  end

  test "the node header links a system with a view to its history" do
    previous = Application.get_env(:secant_service, :systems)
    on_exit(fn -> Application.put_env(:secant_service, :systems, previous) end)
    Application.put_env(:secant_service, :systems, [SecantServiceWeb.TestSystems.ViewOnly])

    systems = %{"panel1" => %{"system" => "Panel:0", "modules" => %{"main" => "m1"}}}
    node = generate(sec_node(custom_properties: %{"systems" => systems}))

    module =
      generate(sec_module(sec_node_id: node.uuid, name: "m1", interface_classes: ["Readable"]))

    generate(parameter(name: "value", module_id: module.id))

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert view |> element("#system-view-link-panel1") |> render() =~
             ~s(href="/browse/node/#{node.uuid}/systems/panel1")

    assert view |> element("#open-system-view") |> render() =~
             ~s(href="/browse/node/#{node.uuid}/systems/panel1")
  end

  describe "the session interval" do
    defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)
    defp ms(iso), do: DateTime.to_unix(at(iso), :millisecond)

    defp iso_ms(iso),
      do: iso |> ms() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

    # a session recorded 08:00–12:00 and 13:00–17:00, with two modules
    defp recorded_session(opts \\ []) do
      node = generate(sec_node(Keyword.get(opts, :node, [])))

      for name <- ["galvanostat", "potentiostat"] do
        module =
          generate(
            sec_module(sec_node_id: node.uuid, name: name, interface_classes: ["Readable"])
          )

        generate(parameter(name: "value", module_id: module.id))
        generate(parameter(name: "pollinterval", module_id: module.id))
      end

      for {from, to} <- Keyword.get(opts, :spans, [{"08", "12"}, {"13", "17"}]) do
        record_span!(node, at("2026-03-02T#{from}:00:00Z"), at("2026-03-02T#{to}:00:00Z"))
      end

      node
    end

    defp page(node, query), do: "/browse/node/#{node.uuid}?" <> URI.encode_query(query)

    defp interval_query(from, to), do: [from: iso_ms(from), to: iso_ms(to)]

    defp attr(view, selector, name) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute(name)
      |> List.first()
    end

    test "without an interval the bar and the plot show the whole session" do
      node = recorded_session()
      {:ok, view, _html} = live(build_conn(), page(node, module: "galvanostat"))

      assert has_element?(view, "#session-interval")

      assert attr(view, "#session-interval", "data-start") ==
               to_string(ms("2026-03-02T08:00:00Z"))

      assert attr(view, "#session-interval", "data-end") == to_string(ms("2026-03-02T17:00:00Z"))
      assert attr(view, "#session-interval", "data-from") == to_string(ms("2026-03-02T08:00:00Z"))
      assert attr(view, "#session-interval", "data-to") == to_string(ms("2026-03-02T17:00:00Z"))

      assert attr(view, "#session-interval", "data-gaps") ==
               Jason.encode!([[ms("2026-03-02T12:00:00Z"), ms("2026-03-02T13:00:00Z")]])

      assert attr(view, "#history-panel", "data-session-interval") == ""
      # the plot's time axis spans the session
      assert attr(view, "#history-panel", "data-session-start") ==
               to_string(ms("2026-03-02T08:00:00Z"))

      assert attr(view, "#history-panel", "data-session-end") ==
               to_string(ms("2026-03-02T17:00:00Z"))

      render_async(view, 2_000)
    end

    test "an interval in the address goes to the bar and the plot's host" do
      node = recorded_session()

      {:ok, view, _html} =
        live(
          build_conn(),
          page(
            node,
            [module: "galvanostat"] ++
              interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z")
          )
        )

      from = ms("2026-03-02T09:00:00Z")
      to = ms("2026-03-02T10:00:00Z")
      assert attr(view, "#session-interval", "data-from") == to_string(from)
      assert attr(view, "#session-interval", "data-to") == to_string(to)
      assert attr(view, "#history-panel", "data-session-interval") == "#{from},#{to}"
    end

    test "the interval stays while clicking through modules and parameters" do
      node = recorded_session()
      query = interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z")
      {:ok, view, _html} = live(build_conn(), page(node, [module: "galvanostat"] ++ query))
      # a plot's query is not cut off by the next click
      render_async(view, 2_000)
      host = attr(view, "#history-panel", "data-session-interval")

      view |> element("#rail-potentiostat") |> render_click()
      assert_patch(view, page(node, [module: "potentiostat"] ++ query))
      assert attr(view, "#history-panel", "data-session-interval") == host
      render_async(view, 2_000)

      render_click(view, "plot_parameter", %{"param" => "pollinterval"})
      assert attr(view, "#history-panel", "data-session-interval") == host
      render_async(view, 2_000)
    end

    test "a gesture's interval goes into the address, and opening it shows it" do
      node = recorded_session()
      {:ok, view, _html} = live(build_conn(), page(node, module: "galvanostat"))

      render_hook(view, "interval_end", %{
        "from" => ms("2026-03-02T09:40:00Z"),
        "to" => ms("2026-03-02T10:00:00Z")
      })

      path =
        page(
          node,
          [module: "galvanostat"] ++
            interval_query("2026-03-02T09:40:00Z", "2026-03-02T10:00:00Z")
        )

      assert_patch(view, path)

      {:ok, fresh, _html} = live(build_conn(), path)

      assert attr(fresh, "#session-interval", "data-from") ==
               to_string(ms("2026-03-02T09:40:00Z"))

      # back to the whole session: out of the address
      render_hook(view, "interval_end", %{
        "from" => ms("2026-03-02T08:00:00Z"),
        "to" => ms("2026-03-02T17:00:00Z")
      })

      assert_patch(view, page(node, module: "galvanostat"))
    end

    test "an interval the bar did not send is pushed to it" do
      node = recorded_session()
      {:ok, view, _html} = live(build_conn(), page(node, module: "galvanostat"))

      render_patch(
        view,
        page(
          node,
          [module: "galvanostat"] ++
            interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z")
        )
      )

      assert_push_event(view, "session-interval", %{
        from: from,
        to: to
      })

      assert {from, to} == {ms("2026-03-02T09:00:00Z"), ms("2026-03-02T10:00:00Z")}

      render_patch(view, page(node, module: "galvanostat"))
      assert_push_event(view, "session-interval", %{from: nil, to: nil})
    end

    test "another session opens at its whole session" do
      node = recorded_session()
      other = recorded_session(spans: [{"14", "15"}])

      {:ok, _view, _html} =
        live(
          build_conn(),
          page(node, interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z"))
        )

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{other.uuid}")
      assert attr(view, "#session-interval", "data-from") == to_string(ms("2026-03-02T14:00:00Z"))
      assert attr(view, "#session-interval", "data-to") == to_string(ms("2026-03-02T15:00:00Z"))
    end

    test "a session without recording spans has no bar and ignores an interval" do
      node = recorded_session(spans: [])

      {:ok, view, _html} =
        live(
          build_conn(),
          page(
            node,
            [module: "galvanostat"] ++
              interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z")
          )
        )

      refute has_element?(view, "#session-interval")
      assert has_element?(view, "#history-panel")
      refute has_element?(view, "#history-panel[data-session-interval]")

      render_hook(view, "interval_end", %{"from" => 1, "to" => 2})
      refute_patched(view)
    end

    test "a definitions load keeps the module and the interval" do
      previous = Application.get_env(:secant_service, :systems)
      on_exit(fn -> Application.put_env(:secant_service, :systems, previous) end)
      Application.put_env(:secant_service, :systems, [SecantServiceWeb.TestSystems.ViewOnly])

      systems = %{"panel1" => %{"system" => "Panel:0", "modules" => %{"main" => "galvanostat"}}}
      node = recorded_session(node: [custom_properties: %{"systems" => systems}])
      query = interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z")
      {:ok, view, _html} = live(build_conn(), page(node, [module: "potentiostat"] ++ query))

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        SecantService.Topics.system_definitions(),
        {:system_definitions, SecantServiceWeb.Systems.generation() + 1}
      )

      {to, _flash} = assert_redirect(view, 1_000)
      assert to == page(node, [module: "potentiostat"] ++ query)
    end

    test "the session bar replaces the plot's time range slider" do
      with_bar = recorded_session()
      {:ok, view, _html} = live(build_conn(), page(with_bar, module: "galvanostat"))
      render_async(view, @async_timeout)
      assert has_element?(view, "#session-interval")
      refute has_element?(view, "[id^='rangeslider-btn-']")

      without = recorded_session(spans: [])
      {:ok, view, _html} = live(build_conn(), page(without, module: "galvanostat"))
      render_async(view, @async_timeout)
      assert has_element?(view, "[id^='rangeslider-btn-']")
    end

    test "the links to the system views carry the interval" do
      previous = Application.get_env(:secant_service, :systems)
      on_exit(fn -> Application.put_env(:secant_service, :systems, previous) end)
      Application.put_env(:secant_service, :systems, [SecantServiceWeb.TestSystems.ViewOnly])

      systems = %{"panel1" => %{"system" => "Panel:0", "modules" => %{"main" => "galvanostat"}}}
      node = recorded_session(node: [custom_properties: %{"systems" => systems}])
      query = interval_query("2026-03-02T09:00:00Z", "2026-03-02T10:00:00Z")
      {:ok, view, _html} = live(build_conn(), page(node, query))

      expected = "/browse/node/#{node.uuid}/systems/panel1?" <> URI.encode_query(query)
      assert attr(view, "#open-system-view", "href") == expected
      assert attr(view, "#system-view-link-panel1", "href") == expected

      # after a gesture, too
      render_hook(view, "interval_end", %{
        "from" => ms("2026-03-02T15:00:00Z"),
        "to" => ms("2026-03-02T15:30:00Z")
      })

      assert attr(view, "#open-system-view", "href") ==
               "/browse/node/#{node.uuid}/systems/panel1?" <>
                 URI.encode_query(interval_query("2026-03-02T15:00:00Z", "2026-03-02T15:30:00Z"))
    end
  end
end
