defmodule SecantServiceWeb.DistributedHistoryLiveTest do
  @moduledoc """
  The history of a system spread over several nodes: its runs, the sessions it
  is assembled from at a time, times without a view, the lanes, and the ways
  there.
  """
  use SecantServiceWeb.ConnCase, async: false

  alias SecantService.DistributedSystems
  alias SecantService.SecNodes
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet}

  @root "magnet"
  # Tuesday; `{1, "18:00"}` is a day later
  @day ~U[2026-03-03 00:00:00.000000Z]
  @status %{
    "type" => "tuple",
    "members" => [
      %{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}},
      %{"type" => "string"}
    ]
  }

  @channel ["AcquisitionChannel", "Readable"]
  @data %{"type" => "matrix", "names" => ["t"], "maxlen" => [1000], "elementtype" => "<f8"}

  setup do
    put_env(:systems, [PowerSupply, VectorMagnet])
    # ticks only when a test sends one
    put_env(:system_view_tick_ms, 3_600_000)
    :ok = DistributedSystems.remember(@root, known(%{}))
  end

  defp at({days, time}), do: DateTime.add(at(time), days, :day)

  defp at(time) do
    [h, m] = time |> String.split(":") |> Enum.map(&String.to_integer/1)
    DateTime.add(@day, h * 60 + m, :minute)
  end

  defp iso(time), do: time |> at() |> History.to_ms() |> History.iso()

  defp known(sessions) do
    %{
      system: "VectorMagnet",
      version: 0,
      description: nil,
      nodes: %{"a" => %{address: "h:1", roles: []}, "b" => %{address: "h:2", roles: []}},
      sessions: sessions
    }
  end

  # A session of the node `name` that provides `roles` of the axis X, each by
  # a module `dev_<role>`, recorded in `spans`, with a reading of each
  # parameter at the start of a span: `value` and one more than it, …
  defp session(name, port, roles, value, spans, opts \\ []) do
    systems = %{
      @root => %{"system" => "VectorMagnet:0", "modules" => %{"X" => "axis"}},
      "axis" => %{
        "system" => Keyword.get(opts, :system, "PowerSupply:0"),
        "modules" => Map.new(roles, &{&1, "dev_" <> &1})
      }
    }

    node =
      generate(
        sec_node(
          equipment_id: name,
          host: "h",
          port: port,
          custom_properties: %{"systems" => systems}
        )
      )

    for role <- roles do
      module =
        generate(
          sec_module(
            sec_node_id: node.uuid,
            name: "dev_" <> role,
            interface_classes: Keyword.get(opts, :classes, ["Readable"])
          )
        )

      number = generate(parameter(name: "value", module_id: module.id))
      readings = for {{from, _}, i} <- Enum.with_index(spans), do: {value + i, at(from)}
      insert_readings!(number, readings)

      if role == "current" do
        target = generate(parameter(name: "target", module_id: module.id, readonly: false))
        status = generate(parameter(name: "status", module_id: module.id, datainfo: @status))
        insert_readings!(target, [{1.0, at(elem(hd(spans), 0))}])
        insert_readings!(status, [{[100, "idle"], at(elem(hd(spans), 0))}])
      end
    end

    for {from, to} <- spans, do: record_span!(node, at(from), at(to))
    contributed = opts |> Keyword.get(:contributed, elem(hd(spans), 0)) |> at()
    :ok = DistributedSystems.remember(@root, known(%{node.uuid => contributed}))
    node
  end

  # Tuesday from 18:00 to 19:00: `a` provides the current all the time, `b` the
  # voltage until 18:20 and, changed, from 18:25 also the power
  defp measurement do
    %{
      a: session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}]),
      b1: session("b", 2, ["voltage"], 20.0, [{"18:00", "18:20"}]),
      b2: session("b", 2, ["voltage", "power"], 30.0, [{"18:25", "19:00"}])
    }
  end

  defp history_path(query \\ [], path \\ "magnet.X"),
    do: "/distributed/#{path}/history" <> if(query == [], do: "", else: "?" <> encode(query))

  defp encode(query),
    do: URI.encode_query(for {key, time} <- query, do: {key, iso(time)})

  defp open(query \\ [], path \\ "magnet.X") do
    {:ok, view, _html} = live(build_conn(), history_path(query, path))
    render_async(view, 2_000)
    view
  end

  defp toggle_lanes(view), do: view |> element("#history-lanes-toggle") |> render_click()

  defp scrub(view, time) do
    render_hook(view, "scrub_end", %{"at" => History.to_ms(at(time))})
    render_async(view, 2_000)
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp shown(view), do: History.iso(assigns(view).shown)

  defp plot(node), do: ~s(#sv-body [id*="#{Widgets.plot_id(node.uuid, "current")}"])

  # a controller of no role, with two channels of which `dev_current` is one
  defp add_controller(node) do
    channels = %{"t" => "queue_t", "i" => "dev_current"}

    generate(
      sec_module(
        sec_node_id: node.uuid,
        name: "queue",
        interface_classes: ["AcquisitionController"],
        custom_properties: %{"acquisition_channels" => channels}
      )
    )

    generate(sec_module(sec_node_id: node.uuid, name: "queue_t", interface_classes: @channel))

    for %{name: name, id: id} <- SecNodes.get_sec_node!(node.uuid).modules,
        name in Map.values(channels),
        do: Ash.create!(SecNodes.Command, %{module_id: id, name: "get_data", result: @data})
  end

  describe "the view at a time" do
    test "is assembled from the sessions of that time, read-only" do
      measurement()
      view = open(at: "18:10")

      assert has_element?(view, "#sv-current", "10.0")
      assert has_element?(view, "#sv-voltage", "20.0")
      refute has_element?(view, "#sv-power-part")
      refute has_element?(view, "#sv-body [data-offline]")
      refute has_element?(view, "[data-away]")
      refute has_element?(view, "#sv-body button:not([disabled])[phx-click=sv_command]")
      assert shown(view) == iso("18:10")
    end

    test "while a node is off its last values are marked, and it is named" do
      measurement()
      view = open(at: "18:22")

      assert has_element?(view, "#sv-voltage [data-offline]", "20.0")
      refute has_element?(view, "#sv-current [data-offline]")
      assert has_element?(view, ~s([data-away="b"]), "not recorded")

      # and after it came back with a changed description
      scrub(view, "18:30")
      assert has_element?(view, "#sv-voltage", "30.0")
      assert has_element?(view, "#sv-power-part")
      refute has_element?(view, "[data-offline]")
      refute has_element?(view, "[data-away]")

      scrub(view, "18:10")
      assert has_element?(view, "#sv-voltage", "20.0")
      refute has_element?(view, "#sv-power-part")
    end

    test "only the plot of the node that changed is another one" do
      a1 = session("a", 1, ["current"], 10.0, [{"18:00", "18:20"}])
      session("b", 2, ["voltage"], 20.0, [{"18:00", "19:00"}])
      a2 = session("a", 1, ["current"], 11.0, [{"18:25", "19:00"}])

      view = open(at: "18:10")
      assert has_element?(view, plot(a1))
      assert %{span: {from, to}} = assigns(view).sys
      assert {from, to} == {History.to_ms(at("18:00")), History.to_ms(at("19:00"))}

      scrub(view, "18:22")
      assert has_element?(view, plot(a1))
      assert has_element?(view, "#sv-body [data-offline]", "not recorded")

      scrub(view, "18:40")
      assert has_element?(view, plot(a2))
      refute has_element?(view, plot(a1))
      assert has_element?(view, "#history-plots-note", "Plots end with the")
    end

    test "the plot of a node that did not change stays, by its id, while another did" do
      %{a: a} = measurement()
      view = open(at: "18:10")
      assert has_element?(view, plot(a))
      scrub(view, "18:30")
      assert has_element?(view, "#sv-power-part")
      assert has_element?(view, plot(a))
    end

    test "at the end of a run no node is marked, and nothing needs to be running" do
      session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}])
      session("b", 2, ["voltage"], 20.0, [{"18:00", "18:59"}])
      # a minute is more than nodes switched off together take
      assert has_element?(open(), ~s([data-away="b"]))

      view = open([at: "18:59"], @root)
      assert has_element?(view, "#sv-body", @root)
      refute has_element?(view, "[data-away]")
      refute has_element?(view, "#open-live")
    end

    test "a subsystem is reached at the same time" do
      measurement()
      sys = open([at: "18:10"], @root) |> assigns() |> Map.fetch!(:sys)
      assert Widgets.subsystem_path(sys, "X") == history_path(at: "18:10")
    end

    test "has the acquisition sources of all modules of its nodes" do
      a = session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}], classes: @channel)
      session("b", 2, ["voltage"], 20.0, [{"18:00", "19:00"}])
      # its controller is no part of the system
      add_controller(a)
      sys = open(at: "18:10") |> assigns() |> Map.fetch!(:sys)

      assert %{controller: "queue", role: "i"} =
               sys.acquisition_sources[{a.uuid, "dev_current"}]

      refute Enum.any?(sys.modules, fn {_role, module} -> module.name == "queue" end)
    end
  end

  describe "reading" do
    test "a state within the same sessions takes one query, and no description" do
      measurement()
      # a body without trends, which read for themselves
      view = open([at: "18:10"], @root)
      {_, queries} = count_queries(fn -> scrub(view, "18:15") end)
      assert queries == 1
      # what a node being off changes needs no other
      {_, queries} = count_queries(fn -> scrub(view, "18:22") end)
      assert queries == 1
      assert has_element?(view, ~s([data-away="b"]))
    end

    test "a fast drag over restarts ends at the release, whatever was read before" do
      session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}])

      for i <- 0..9 do
        from = "18:0#{i}"
        to = if i == 9, do: "19:00", else: "18:0#{i + 1}"
        session("b", 2, ["voltage"], 100.0 + i, [{from, to}])
      end

      view = open(at: "18:00")

      for i <- 1..8,
          do: render_hook(view, "scrub", %{"at" => History.to_ms(at("18:0#{i}")) + 30_000})

      render_hook(view, "scrub_end", %{"at" => History.to_ms(at("18:03")) + 30_000})

      SecantService.NodeFixtures.eventually(fn ->
        assigns(view).reading == nil and
          assigns(view).shown == History.to_ms(at("18:03")) + 30_000
      end)

      assert has_element?(view, "#sv-voltage", "103.0")
    end

    test "a session purged meanwhile counts as not there" do
      %{b2: b2} = measurement()
      view = open(at: "18:10")
      Ash.destroy!(b2)
      scrub(view, "18:30")

      assert has_element?(view, "#sv-current", "10.0")
      refute has_element?(view, "#sv-voltage-part")
      scrub(view, "18:10")
      assert has_element?(view, "#sv-voltage", "20.0")
    end

    @tag :capture_log
    test "a failed read keeps the state, and the next move shows the right one" do
      measurement()
      view = open(at: "18:10")
      put_env(:system_view_history_reader, fn _ids, _at -> raise "database is off" end)
      scrub(view, "18:30")
      assert shown(view) == iso("18:10")
      assert has_element?(view, "#sv-voltage", "20.0")

      Application.delete_env(:secant_service, :system_view_history_reader)
      scrub(view, "18:31")
      assert shown(view) == iso("18:31")
      assert has_element?(view, "#sv-voltage", "30.0")
    end
  end

  describe "times without a view" do
    test "a required role that nobody provided yet, until the cursor passes" do
      session("b", 2, ["voltage"], 20.0, [{"18:00", "19:00"}])
      session("a", 1, ["current"], 10.0, [{"18:05", "19:00"}])

      view = open(at: "18:02")
      assert has_element?(view, ~s(#history-no-view [data-role="current"]))
      assert has_element?(view, ~s([data-away="a"]), "not recorded yet")
      assert has_element?(view, "#history-timeline")
      refute has_element?(view, "#sv-body")

      scrub(view, "18:06")
      assert has_element?(view, "#sv-current", "10.0")
      refute has_element?(view, "#history-no-view")
    end

    test "two that both belonged and provided one role" do
      session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}])
      session("b", 2, ["current"], 20.0, [{"18:10", "19:00"}])

      view = open(at: "18:30")
      assert has_element?(view, "#history-no-view [data-problems]", "magnet.X.current")
      assert has_element?(view, "#history-no-view [data-problems]", "a (dev_current)")
      assert has_element?(view, "#history-no-view [data-problems]", "b (dev_current)")
      scrub(view, "18:05")
      assert has_element?(view, "#sv-current", "10.0")
    end

    test "nothing to show at all" do
      view = open()
      assert has_element?(view, "#system-unavailable", "has no recording")
      refute has_element?(view, "#history-timeline")

      view = open([], "nothing")
      assert has_element?(view, "#system-unavailable", "no distributed system nothing")

      # whatever a browser sends
      assert render_hook(view, "play", %{}) =~ "system-unavailable"
    end
  end

  describe "runs" do
    defp two_evenings do
      %{
        a:
          session("a", 1, ["current"], 10.0, [
            {"18:00", "19:00"},
            {{1, "18:00"}, {1, "19:00"}}
          ]),
        b1: session("b", 2, ["voltage"], 20.0, [{"18:00", "19:00"}]),
        b2: session("b", 2, ["voltage"], 30.0, [{{1, "18:00"}, {1, "19:00"}}])
      }
    end

    test "the address finds the run of its time" do
      two_evenings()

      for {query, expected} <- [
            {[], {1, "19:00"}},
            {[at: "18:10"], "18:10"},
            {[at: {1, "03:00"}], "19:00"},
            {[at: "02:00"], "18:00"},
            {[from: "18:10", to: "18:20"], "18:20"},
            # half an interval, or a reversed one, is none
            {[to: "18:20"], {1, "19:00"}},
            {[from: "18:20", to: "18:10"], {1, "19:00"}}
          ],
          do: assert(shown(open(query)) == iso(expected), inspect(query))

      {:ok, view, _} = live(build_conn(), history_path() <> "?at=nonsense")
      assert shown(view) == iso({1, "19:00"})

      # as without a time, the interval then says which
      query = "?at=nonsense&" <> encode(from: "18:10", to: "18:20")
      {:ok, view, _} = live(build_conn(), history_path() <> query)
      assert shown(view) == iso("18:20")
    end

    test "one is left for the next, with its own timeline, also while playing" do
      two_evenings()
      me = self()
      view = open(at: {1, "18:10"})
      refute has_element?(view, "#run-next[href]")
      assert has_element?(view, "#history-runs", "Run 2 of 2")

      # a read held back, and playback running
      put_env(:system_view_history_reader, fn ids, at ->
        send(me, {:reading, self()})
        receive do: (:go -> SecNodes.latest_readings(ids, at: at))
      end)

      render_click(view, "play")
      assert_receive {:reading, reader}
      Application.delete_env(:secant_service, :system_view_history_reader)

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> element("#run-previous") |> render_click()

      send(reader, :go)
      assert to == history_path(at: "19:00")

      view = open(at: "19:00")
      assert has_element?(view, "#sv-voltage", "20.0")
      assert assigns(view).range.end == History.to_ms(at("19:00"))
      assert assigns(view).playing == nil
      assert has_element?(view, "#run-next")
      refute has_element?(view, "#run-previous[href]")
    end

    test "going back in the browser to an address of another run opens that one" do
      two_evenings()
      view = open(at: {1, "18:10"})
      render_patch(view, history_path(at: {1, "18:20"}))
      render_async(view, 2_000)
      assert shown(view) == iso({1, "18:20"})

      assert {:error, {:live_redirect, %{to: to}}} =
               live_patch_away(view, history_path(at: "18:10"))

      assert to == history_path(at: "18:10")
    end

    test "going back or forward to another system's history opens that one" do
      %{a: a} = measurement()
      part = "/browse/node/#{a.uuid}/systems/axis"
      query = "?" <> encode(at: "18:10")

      # from a run, a session, and a page without a view
      for from <- [history_path(at: "18:20"), part <> query, "/distributed/nothing/history"],
          to <- [history_path([at: "18:10"], @root), part <> query, "/distributed/none/history"],
          from != to do
        {:ok, view, _html} = live(build_conn(), from)
        assert {:error, {:live_redirect, %{to: ^to}}} = live_patch_away(view, to)
      end
    end

    test "a view with pages: the page stays over runs, times without it and playback" do
      two_evenings()
      put_env(:systems, [SecantServiceWeb.TestSystems.PowerSupplyPages, VectorMagnet])
      page = &(history_path(&1) <> "&page=voltage")
      {:ok, view, _html} = live(build_conn(), page.(at: "18:10"))
      render_async(view, 2_000)
      assert has_element?(view, "#view-page-voltage:not([hidden])")

      # an older run, with the whole of it as the interval
      render_click(view, "play")
      view |> element("#view-tab-current") |> render_click()
      assert has_element?(view, "#view-page-current:not([hidden])")
      assert assigns(view).playing
      view |> element("#view-tab-voltage") |> render_click()
      render_click(view, "pause")

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> element("#run-next") |> render_click()

      assert to =~ "page=voltage"
      other = page.(at: {1, "18:10"})
      {:ok, view, _html} = live(build_conn(), page.(at: "18:10"))
      assert {:error, {:live_redirect, %{to: ^other}}} = live_patch_away(view, other)
    end

    test "the page stays over times without a view, and with the lanes" do
      session("a", 1, ["voltage"], 10.0, [{"18:00", "19:00"}])
      session("b", 2, ["current"], 20.0, [{"18:30", "19:00"}])
      put_env(:systems, [SecantServiceWeb.TestSystems.PowerSupplyPages, VectorMagnet])
      {:ok, view, _html} = live(build_conn(), history_path(at: "18:40") <> "&page=voltage")
      render_async(view, 2_000)
      toggle_lanes(view)
      assert_patched(view, history_path(at: "18:40") <> "&nodes=open&page=voltage")

      scrub(view, "18:10")
      refute has_element?(view, "#view-tabs")
      scrub(view, "18:50")
      assert has_element?(view, "#view-page-voltage:not([hidden])")

      view |> element("#view-tab-current") |> render_click()
      assert_patched(view, history_path(at: "18:50") <> "&nodes=open&page=current")
      assert has_element?(view, "#history-lanes")
    end

    test "a page of a part that joined later comes back with it" do
      session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}])
      session("b", 2, ["voltage"], 20.0, [{"18:30", "19:00"}])
      put_env(:systems, [SecantServiceWeb.TestSystems.PowerSupplyPages, VectorMagnet])
      {:ok, view, _html} = live(build_conn(), history_path(at: "18:40") <> "&page=voltage")
      render_async(view, 2_000)
      assert has_element?(view, "#view-page-voltage:not([hidden])")

      scrub(view, "18:10")
      assert has_element?(view, "#view-page-overview:not([hidden])")
      refute has_element?(view, "#view-tab-voltage")
      scrub(view, "18:50")
      assert has_element?(view, "#view-page-voltage:not([hidden])")
    end

    test "the query names no other page" do
      %{a: a} = measurement()
      other = "local_name[x]=y&uuid=z"
      {:ok, view, _html} = live(build_conn(), history_path(at: "18:10") <> "&" <> other)
      assert has_element?(view, "h1", "magnet.X")

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{a.uuid}/systems/axis?path=magnet")
      assert has_element?(view, "h1", "axis")
      send(view.pid, {:system_definitions, 1})
      assert {"/browse/node/" <> _, _flash} = assert_redirect(view, 1_000)
    end

    # a patch that the page answers by leaving
    defp live_patch_away(view, path) do
      render_patch(view, path)
      {path, _flash} = assert_redirect(view, 1_000)
      {:error, {:live_redirect, %{to: path}}}
    end

    test "a long list is cut, and the older ones are reached run by run" do
      spans = for day <- 0..59, do: {{day, "18:00"}, {day, "18:10"}}
      session("a", 1, ["current"], 10.0, spans)
      view = open()
      ms = History.to_ms(at({10, "18:00"}))
      assert has_element?(view, "#run-#{ms}")
      refute has_element?(view, "#run-#{History.to_ms(at({9, "18:00"}))}")
      assert has_element?(view, "#history-runs", "and 10 older")

      view = open(at: {1, "18:05"})
      assert has_element?(view, ~s(#run-previous[href="#{history_path(at: "18:10")}"]))
    end

    test "playback goes on while one node is off, and jumps when all are" do
      session("a", 1, ["current"], 10.0, [{"18:00", "18:40"}, {"18:50", "19:00"}])
      session("b", 2, ["voltage"], 20.0, [{"18:00", "18:20"}, {"18:25", "18:40"}])
      now = :counters.new(1, [])
      put_env(:system_view_clock, fn -> :counters.get(now, 1) end)

      # two seconds at 60× are two minutes
      play = fn from ->
        view = open(at: from)
        render_click(view, "play")
        :counters.add(now, 1, 2_000)
        send(view.pid, {:tick, assigns(view).playing.token})

        SecantService.NodeFixtures.eventually(fn ->
          shown(view) != iso(from) and assigns(view).reading == nil
        end)

        shown(view)
      end

      assert play.("18:19") == iso("18:21")
      assert play.("18:39") == iso("18:51")
      assert has_element?(open(at: "18:45"), "#history-not-recorded")
      refute has_element?(open(at: "18:22"), "#history-not-recorded")
    end
  end

  test "a load of the system definitions keeps the time, also where there is no view" do
    measurement()
    view = open(at: "18:10")
    send(view.pid, {:system_definitions, 1})
    assert {path, _flash} = assert_redirect(view, 1_000)
    assert path == history_path(at: "18:10")

    view = open([], "nothing")
    send(view.pid, {:system_definitions, 1})
    assert {"/distributed/nothing/history", _flash} = assert_redirect(view, 1_000)
  end

  describe "lanes" do
    test "a run of a single moment has its bar in full" do
      session("a", 1, ["current"], 10.0, [{"18:00", "18:00"}])
      view = open()
      toggle_lanes(view)
      bar = ~s([data-lane="a"] [data-session][style="left: 0%; width: 100%"])
      assert has_element?(view, bar)
      assert has_element?(view, bar <> ~s( [data-piece][style="left: 0%; width: 100%"]))
    end

    test "one per node, its sessions leading to their recordings" do
      %{b1: b1, b2: b2} = measurement()
      view = open(at: "18:10")
      toggle_lanes(view)

      assert has_element?(view, ~s([data-lane="a"] [data-session]))
      lane = ~s([data-lane="b"])
      assert has_element?(view, ~s|#{lane} [data-session="#{b1.uuid}"]:not([data-later])|)
      second = ~s(#{lane} [data-session="#{b2.uuid}"][data-later])
      assert view |> element(second) |> render() =~ "/browse/node/#{b2.uuid}"

      # a pause of one session leaves a click to what is under it
      assert has_element?(view, second <> ".pointer-events-none")
      assert has_element?(view, second <> " [data-piece].pointer-events-auto")

      # over the same stretch as the cursor's track
      render_hook(view, "interval_end", %{
        "from" => History.to_ms(at("18:00")),
        "to" => History.to_ms(at("18:10"))
      })

      refute has_element?(view, second)
      assert has_element?(view, ~s(#{lane} [data-session="#{b1.uuid}"]))
    end

    test "are collapsed at first, and then neither worked out nor missed" do
      measurement()
      view = open(at: "18:22")
      button = "#history-lanes-toggle"
      assert has_element?(view, button <> "[aria-expanded=false]", "2 nodes")
      refute has_element?(view, "#history-lanes")
      assert assigns(view).lanes == nil
      # what does not need them
      assert has_element?(view, "[data-away=b]", "not recorded")
      assert has_element?(view, "#history-plots-note")

      toggle_lanes(view)
      assert_patched(view, history_path(at: "18:22") <> "&nodes=open")
      assert has_element?(view, button <> "[aria-expanded=true]")
      assert has_element?(view, "#history-lanes [data-lane=b]")

      scrub(view, "18:10")
      assert_patched(view, history_path(at: "18:10") <> "&nodes=open")
      assert has_element?(view, "#history-lanes")

      toggle_lanes(view)
      assert_patched(view, history_path(at: "18:10"))
      refute has_element?(view, "#history-lanes")
    end

    test "stay open for another run, by a link and by the browser, and over a definitions load" do
      two_evenings()
      path = &(history_path(at: &1) <> "&nodes=open")
      view = open(at: {1, "18:10"})
      refute view |> element("#run-previous") |> render() =~ "nodes=open"
      toggle_lanes(view)
      assert has_element?(view, ~s(#run-previous[href="#{path.("19:00")}"]))
      assert view |> element("[data-run][aria-current]") |> render() =~ "nodes=open"

      {:ok, other, _html} = live(build_conn(), path.("19:00"))
      assert has_element?(other, "#history-lanes")

      send(other.pid, {:system_definitions, 1})
      assert {to, _flash} = assert_redirect(other, 1_000)
      assert to == path.("19:00")

      assert {:error, {:live_redirect, %{to: to}}} = live_patch_away(view, path.("18:10"))
      assert to == path.("18:10")
    end

    test "open during playback without setting it back, the address follows later" do
      measurement()
      now = start_supervised!({Agent, fn -> 0 end})
      put_env(:system_view_clock, fn -> Agent.get(now, & &1) end)
      view = open(at: "18:10")
      render_click(view, "play")
      render_async(view, 2_000)
      # five minutes at 60×
      Agent.update(now, fn _ -> 5_000 end)
      send(view.pid, {:tick, assigns(view).playing.token})
      render_async(view, 2_000)
      assert shown(view) == iso("18:15")

      toggle_lanes(view)
      assert has_element?(view, "#history-lanes")
      assert assigns(view).playing
      assert shown(view) == iso("18:15")

      render_click(view, "pause")
      assert_patched(view, history_path(at: "18:15") <> "&nodes=open")
      assert has_element?(view, "#history-lanes")
    end
  end

  describe "the subsystem menu" do
    defp entry(path), do: "#subsystem-" <> Base.encode16("distributed/" <> path, case: :lower)

    test "leads to the other systems, at the time and with the interval on screen" do
      measurement()
      put_env(:systems, [PowerSupply, VectorMagnet])
      query = [at: "18:10", from: "18:05", to: "18:15"]
      view = open(query)
      assert has_element?(view, "#subsystem-menu [data-nodes='2']")
      assert has_element?(view, entry("magnet.X") <> "[aria-current=page]")
      assert has_element?(view, ~s(a#{entry("magnet")}[href="#{history_path(query, "magnet")}"]))

      {:ok, view, _html} = live(build_conn(), history_path(query, "magnet"))
      assert has_element?(view, entry("magnet") <> "[aria-current=page]")
      assert has_element?(view, ~s(a#{entry("magnet.X")}[href="#{history_path(query)}"]))
    end

    test "follows the sessions of the time, also where the system on screen is not there" do
      part = fn role, axis, module ->
        %{
          @root => %{"system" => "VectorMagnet:0", "modules" => %{role => axis}},
          axis => %{"system" => "PowerSupply:0", "modules" => %{"current" => module}}
        }
      end

      late =
        for {name, port, role, from} <- [{"a", 1, "X", "18:00"}, {"b", 2, "Y", "18:30"}] do
          systems = part.(role, "axis", "dev")

          node = [
            equipment_id: name,
            host: "h",
            port: port,
            custom_properties: %{"systems" => systems}
          ]

          node = generate(sec_node(node))
          module = [sec_node_id: node.uuid, name: "dev", interface_classes: ["Readable"]]
          module = generate(sec_module(module))

          for name <- ~w(value target status),
              do: generate(parameter(name: name, module_id: module.id))

          record_span!(node, at(from), at("19:00"))
          {node.uuid, at(from)}
        end

      :ok = DistributedSystems.remember(@root, known(Map.new(late)))

      view = open([at: "18:10"], "magnet.Y")
      assert has_element?(view, "#history-no-view")
      assert has_element?(view, "a" <> entry("magnet.X"))
      refute has_element?(view, entry("magnet.Y"))

      scrub(view, "18:40")
      assert has_element?(view, entry("magnet.Y") <> "[aria-current=page]")
      assert has_element?(view, "a" <> entry("magnet.X"))
    end

    test "keeps its entries while the nodes contradict each other" do
      session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}])
      session("b", 2, ["current"], 20.0, [{"18:30", "19:00"}])
      view = open(at: "18:10")
      assert has_element?(view, "a" <> entry("magnet"))
      scrub(view, "18:40")
      assert has_element?(view, "#history-no-view", "did not fit together")
      at = history_path([at: "18:40"], "magnet")
      assert has_element?(view, ~s(a#{entry("magnet")}[href="#{at}"]))
    end
  end

  describe "the way back" do
    test "leads to the row of the system, also from where there is no history" do
      %{a: a} = measurement()
      back = "#back-to-systems[href='/browse/systems?system=#{@root}']"
      for path <- ["magnet", "magnet.X"], do: assert(has_element?(open([], path), back))
      # the part of a session is listed there too
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{a.uuid}/systems/axis")
      assert has_element?(view, back)
      assert has_element?(view, "#back-to-session")

      SecantService.Repo.delete_all(SecNodes.RecordingSpan)
      {:ok, view, _html} = live(build_conn(), history_path())
      assert has_element?(view, "#system-unavailable")
      assert has_element?(view, back)

      {:ok, view, _html} = live(build_conn(), "/distributed/nothing/history")
      assert has_element?(view, "#back-to-systems[href='/browse/systems']")
    end
  end

  test "a node that was off early costs two queries more, however often others restarted" do
    session("d", 4, ["power"], 1.0, [{"18:00", "18:01"}])
    session("a", 1, ["current"], 10.0, [{"18:00", "19:00"}])
    voltage = &session("b", 2, ["voltage"], 20.0, [{"18:0#{&1}", "18:0#{&1 + 1}"}])
    count = fn -> fn -> open([at: "18:09"], @root) end |> count_queries() |> elem(1) end

    for i <- 2..3, do: voltage.(i)
    few = count.()
    for i <- 4..8, do: voltage.(i)
    assert count.() == few
  end

  describe "ways to the history" do
    test "from the recording of a node, and from its part's history" do
      %{b1: b1} = measurement()
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{b1.uuid}")
      link = ~s([data-open-distributed="#{@root}"])
      assert has_element?(view, link <> ~s([href="#{history_path([at: "18:20"], @root)}"]))

      query = encode(from: "18:05", to: "18:10")
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{b1.uuid}?#{query}")
      assert has_element?(view, link <> ~s([href="#{history_path([at: "18:10"], @root)}"]))
    end

    test "from the history of a node's part, at the time shown" do
      %{a: a} = measurement()

      {:ok, view, _html} =
        live(build_conn(), "/browse/node/#{a.uuid}/systems/axis?#{encode(at: "18:10")}")

      render_async(view, 2_000)

      assert has_element?(
               view,
               ~s([data-open-distributed="#{@root}"][href="#{history_path([at: "18:10"], @root)}"])
             )

      # with the nodes that belong to it
      assert has_element?(view, "[data-open-distributed] [data-nodes='2']")

      # the page goes along to the same system, not to the one it is a part of
      for {name, page} <- [{@root, "&page=x"}, {"axis", ""}] do
        path = "/browse/node/#{a.uuid}/systems/#{name}?#{encode(at: "18:10")}&page=x"
        {:ok, view, _html} = live(build_conn(), path)
        render_async(view, 2_000)
        to = history_path([at: "18:10"], @root) <> page
        assert has_element?(view, ~s([data-open-distributed][href="#{to}"]))
      end

      # a session's history marks no role, also in a gap
      refute has_element?(view, "[data-offline]")
    end

    test "none from a node that never contributed" do
      node = generate(sec_node())
      record_span!(node, at("18:00"), at("19:00"))
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
      refute has_element?(view, "[data-open-distributed]")
    end
  end
end
