defmodule SecantServiceWeb.SystemRecordingsLiveTest do
  @moduledoc """
  The recordings by system: the switch between the two lists, the rows and what
  they open, systems without a view, and how the page follows changes.
  """
  use SecantServiceWeb.ConnCase, async: false

  import SecantService.NodeFixtures, only: [eventually: 1]

  alias SecantService.DistributedSystems
  alias SecantService.HeldRecordedSystems
  alias SecantService.NodeGroups
  alias SecantService.Topics
  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet, ViewOnly}

  setup do
    put_env(:systems, [PowerSupply, VectorMagnet])
    # read again only when a test asks for it
    put_env(:recorded_systems_read_ms, 3_600_000)
  end

  defp system(modules, reference \\ "PowerSupply:0"),
    do: %{"system" => reference, "modules" => modules}

  @supply ~w(value target status)

  # a session of the node `name` declaring `systems`, recorded from and until
  # some minutes ago (nil: still), with a module `cur` that has `parameters`
  defp session(name, systems, spans, parameters \\ @supply, opts \\ []) do
    opts = [equipment_id: name, host: "h", custom_properties: %{"systems" => systems}] ++ opts
    node = generate(sec_node(opts))

    module =
      generate(sec_module(sec_node_id: node.uuid, name: "cur", interface_classes: ["Readable"]))

    for name <- parameters, do: generate(parameter(module_id: module.id, name: name))

    for {from, to} <- spans,
        do: record_span!(node, ago(from), to && ago(to), alive_until: ago(to || 0))

    node
  end

  defp ago(minutes), do: DateTime.add(DateTime.utc_now(), -minutes, :minute)

  defp remember(root, sessions) do
    :ok =
      DistributedSystems.remember(root, %{
        system: "VectorMagnet",
        version: 0,
        description: nil,
        nodes: Map.new(sessions, &{&1.equipment_id, %{address: "h:1", roles: []}}),
        sessions: Map.new(sessions, &{&1.uuid, ago(1_000_000)})
      })
  end

  defp open(path \\ "/browse/systems") do
    {:ok, view, _html} = live(build_conn(), path)
    settle(view)
  end

  # until the list and then the views are read
  defp settle(view) do
    for _ <- 1..2, do: render_async(view, 2_000)
    view
  end

  defp own(node, name), do: {{:node, node}, name}
  defp row(key), do: "#recorded-" <> NodeGroups.dom_id(key)

  defp toggle(view, key),
    do: view |> element(row(key) <> "-toggle") |> render_click() && settle(view)

  defp recording(key, id), do: "a" <> row(key) <> "-#{id}"

  defp names(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#recorded-systems > li")
    |> LazyHTML.attribute("data-system")
  end

  defp gas(name \\ "gas1"), do: %{name => system(%{"current" => "cur"})}

  test "both lists have the switch, and Recordings is marked for both", %{conn: conn} do
    session("lab", gas(), [{9, 8}])
    {:ok, nodes, _html} = live(conn, "/browse")
    assert has_element?(nodes, "#recordings-by-node[aria-current=page]")
    refute has_element?(nodes, "#recordings-by-system[aria-current]")
    assert has_element?(nodes, "#recordings-by-system[href='/browse/systems']")

    view = open()
    assert has_element?(view, "#recordings-by-system[aria-current=page]")
    assert has_element?(view, "#recordings-by-node[href='/browse']")
    assert has_element?(view, "#nav-browse[aria-current=page]")
    assert names(view) == ["gas1"]
  end

  test "the main navigation goes from now to what was recorded", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/browse")

    ids =
      html |> LazyHTML.from_document() |> LazyHTML.query("nav a") |> LazyHTML.attribute("id")

    assert Enum.filter(ids, &String.starts_with?(&1, "nav-")) ==
             ~w(nav-dashboard nav-systems nav-browse)
  end

  describe "reading" do
    setup do
      put_env(HeldRecordedSystems, self())
      put_env(:recorded_systems_reader, HeldRecordedSystems)
    end

    test "says that it reads, then that nothing was recorded", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/browse/systems")
      assert_receive {:reading, reader}
      assert has_element?(view, "#recorded-systems-loading")
      assert has_element?(view, "#recordings-switch")

      send(reader, :go)
      settle(view)
      refute has_element?(view, "#recorded-systems-loading")
      assert has_element?(view, "#recorded-systems-empty #recorded-to-nodes[href='/browse']")
    end

    test "a failure is said, and trying again shows the list", %{conn: conn} do
      session("lab", gas(), [{9, 8}])
      {:ok, view, _html} = live(conn, "/browse/systems")
      assert_receive {:reading, reader}
      send(reader, :fail)
      settle(view)
      assert has_element?(view, "#recorded-systems-failed[role=alert]")
      refute has_element?(view, "#recorded-systems-loading")

      view |> element("#recorded-systems-retry") |> render_click()
      assert_receive {:reading, reader}
      send(reader, :go)
      settle(view)
      refute has_element?(view, "#recorded-systems-failed")
      assert names(view) == ["gas1"]
    end

    test "what happens during a read causes one more, and the row stays open", %{conn: conn} do
      node = session("lab", gas(), [{9, 8}])
      key = own("lab", "gas1")
      {:ok, view, _html} = live(conn, RecordedSystems.path(key))
      assert_receive {:reading, reader}

      for _ <- 1..5 do
        send(view.pid, {:node_services_ready, {~c"h", 1}, nil})
        send(view.pid, :distributed_systems)
        send(view.pid, :read)
      end

      session("lab", gas("gas2"), [{7, 6}])
      _ = render(view)
      send(reader, :go)
      assert_receive {:reading, reader}
      send(reader, :go)
      settle(view)
      refute_received {:reading, _}

      assert names(view) == ["gas2", "gas1"]
      assert has_element?(view, recording(key, node.uuid))
    end
  end

  describe "matching views" do
    setup do
      put_env(HeldRecordedSystems, self())
      put_env(:recorded_systems_reader, HeldRecordedSystems)
      put_env(:held_descriptions, true)
      node = session("lab", gas(), [{9, 8}])
      key = own("lab", "gas1")
      {:ok, view, _html} = live(build_conn(), RecordedSystems.path(key))
      answer(:reading)
      assert_receive {:describing, matching}
      # the list is there, and leads nowhere yet
      eventually(fn ->
        has_element?(view, "span" <> String.trim_leading(recording(key, node.uuid), "a"))
      end)

      %{view: view, node: node, key: key, matching: matching}
    end

    defp answer(what, with \\ :go) do
      assert_receive {^what, reader}
      send(reader, with)
    end

    defp load_definitions(view), do: send(view.pid, {:system_definitions, 1})

    test "that was given up for a definitions load is not used", ctx do
      %{view: view, key: key, matching: old} = ctx
      # nothing of a single node is left to match
      remember("gas1", [ctx.node])
      send(view.pid, :read)
      answer(:reading)
      eventually(fn -> not has_element?(view, row(key)) end)

      load_definitions(view)
      _ = render(view)
      send(old, :go)
      render_async(view, 2_000)
      assert has_element?(view, row({:distributed, "gas1"}))
      refute has_element?(view, "#recorded-systems-failed")
    end

    test "is not missed when it fails and nothing of it is shown any more", ctx do
      %{view: view, key: key, matching: old} = ctx
      remember("gas1", [ctx.node])
      send(view.pid, :read)
      answer(:reading)
      eventually(fn -> not has_element?(view, row(key)) end)

      send(old, :fail)
      render_async(view, 2_000)
      refute has_element?(view, "#recorded-systems-failed")
    end

    test "leaves no link of the definitions before", ctx do
      %{view: view, key: key, matching: matching} = ctx
      send(matching, :go)
      render_async(view, 2_000)
      assert has_element?(view, recording(key, ctx.node.uuid))

      put_env(:systems, [])
      load_definitions(view)
      assert_receive {:describing, matching}
      refute has_element?(view, recording(key, ctx.node.uuid))
      send(matching, :fail)
      render_async(view, 2_000)
      assert has_element?(view, "#recorded-systems-failed")
      refute has_element?(view, recording(key, ctx.node.uuid))
    end

    test "starts over when definitions are loaded meanwhile", ctx do
      %{view: view, key: key, matching: old} = ctx
      put_env(:systems, [])
      load_definitions(view)
      assert_receive {:describing, new}
      # what became of the first one no longer counts
      ref = Process.monitor(old)
      send(old, :fail)
      assert_receive {:DOWN, ^ref, :process, ^old, _}
      _ = render(view)
      refute has_element?(view, "#recorded-systems-failed")
      refute has_element?(view, row(key) <> "[data-no-view]")
      send(new, :go)
      render_async(view, 2_000)
      assert has_element?(view, row(key) <> "[data-no-view]")
    end

    test "that failed is said until it works, however that comes about", ctx do
      %{view: view, key: key, matching: matching} = ctx
      send(matching, :fail)
      render_async(view, 2_000)
      assert has_element?(view, "#recorded-systems-failed")
      refute has_element?(view, row(key) <> " [data-mark]")

      # a list that can be read does not take it back
      view |> element("#recorded-systems-retry") |> render_click()
      answer(:reading)
      assert_receive {:describing, matching}
      assert has_element?(view, "#recorded-systems-failed")
      assert has_element?(view, "#recorded-systems-retry[disabled]")
      send(matching, :fail)
      render_async(view, 2_000)

      load_definitions(view)
      answer(:describing)
      render_async(view, 2_000)
      refute has_element?(view, "#recorded-systems-failed")
      assert has_element?(view, recording(key, ctx.node.uuid) <> "[href$='/systems/gas1']")
    end
  end

  test "opening a row takes the same number of queries for 2 and for 20 sessions" do
    for {name, count} <- [{"few", 2}, {"many", 20}],
        i <- 1..count,
        do: session("lab", gas(name), [{i * 10, i * 10 - 1}])

    view = open()
    queries = &(fn -> toggle(view, own("lab", &1)) end |> count_queries() |> elem(1))
    assert queries.("few") == 4
    assert queries.("many") == 4
    assert has_element?(view, "[data-recording][href*='/systems/many']")
  end

  describe "a row" do
    test "of one node opens to its sessions, each with its time, one row at a time" do
      long = session("lab", gas(), [{200, 100}])
      now = session("lab", gas(), [{50, nil}])
      old = session("lab", gas(), [], @supply, inserted_at: ago(9_000))
      session("lab", gas("gas2"), [{60, 59}])
      {gas1, gas2} = {own("lab", "gas1"), own("lab", "gas2")}

      view = open()
      assert has_element?(view, row(gas1) <> " [data-nodes]", "lab")
      assert has_element?(view, row(gas1) <> " [data-count='3']")
      assert has_element?(view, row(gas1) <> " [data-last] [data-now]")
      assert has_element?(view, row(gas2) <> " [data-last] time")
      refute has_element?(view, "[data-recording]")

      toggle(view, gas1)
      assert_patched(view, "/browse/systems?system=gas1&node=lab")
      assert has_element?(view, row(gas1) <> "-toggle[aria-expanded=true]")

      for node <- [long, now, old] do
        href = "/browse/node/#{node.uuid}/systems/gas1"
        assert has_element?(view, recording(gas1, node.uuid) <> ~s([href="#{href}"]))
      end

      assert has_element?(view, recording(gas1, long.uuid) <> " [data-length]", "1 h 40 min")
      assert has_element?(view, recording(gas1, now.uuid) <> " [data-now]")
      # nothing says how long it was
      assert view |> element(recording(gas1, old.uuid) <> " [data-length]") |> render() =~
               ~r/>\s*<\/span>/

      toggle(view, gas2)
      assert has_element?(view, row(gas2) <> "-toggle[aria-expanded=true]")
      refute has_element?(view, recording(gas1, now.uuid))
      toggle(view, gas2)
      assert_patched(view, "/browse/systems")
      refute has_element?(view, "[data-recording]")
    end

    test "of a distributed system opens to its runs, with their nodes" do
      a = session("a", gas("hotel"), [{900, 800}, {100, 50}], @supply, port: 1)
      b = session("b", gas("hotel"), [{890, 810}], @supply, port: 2)
      remember("hotel", [a, b])
      key = {:distributed, "hotel"}

      view = open("/browse/systems?system=hotel")
      assert has_element?(view, row(key) <> " [data-nodes] [data-nodes='2']")
      assert has_element?(view, row(key) <> " [data-contributors]", "a, b")

      {:ok, stored} = SecantService.RecordedSystems.read()
      %{systems: [%{recordings: [last, first]}]} = RecordedSystems.list(stored, 0)

      for {run, nodes} <- [{last, "a"}, {first, "a, b"}] do
        query = URI.encode_query(at: History.iso(run.stop))
        link = recording(key, run.start) <> ~s([href="/distributed/hotel/history?#{query}"])
        assert has_element?(view, link, nodes)
      end

      # the history at the end of a run shows that run
      {:ok, history, _html} =
        live(
          build_conn(),
          "/distributed/hotel/history?#{URI.encode_query(at: History.iso(first.stop))}"
        )

      assert has_element?(history, "#history-runs", "Run 1 of 2")
    end

    test "of a run that ended in a conflict leads to its history, which says why" do
      # both provide the same role
      parts = %{
        "hotel" => system(%{"X" => "axis"}, "VectorMagnet:0"),
        "axis" => system(%{"current" => "cur"})
      }

      a = session("a", parts, [], @supply, port: 1)
      b = session("b", parts, [], @supply, port: 2)
      # until the same moment
      for node <- [a, b],
          do: record_span!(node, ~U[2026-01-01 00:00:00Z], ~U[2026-01-01 01:00:00Z])

      remember("hotel", [a, b])

      view = open("/browse/systems?system=hotel")
      refute has_element?(view, "[data-mark]")

      {:error, {:live_redirect, %{to: to}}} =
        view |> element("[data-recording]") |> render_click()

      {:ok, history, _html} = live(build_conn(), to)
      assert has_element?(history, "#history-no-view", "did not fit together")
    end

    test "is found by its address beyond the first 50, and one not listed opens none" do
      for i <- 1..52, do: session("lab", gas("s#{i}"), [{i, i - 1}], [])

      view = open()
      assert length(names(view)) == 50
      view |> element("#more-systems") |> render_click()
      assert length(names(view)) == 52
      refute has_element?(view, "#more-systems")

      key = own("lab", "s51")
      {:ok, view, _html} = live(build_conn(), RecordedSystems.path(key))
      settle(view)
      assert length(names(view)) == 51
      assert has_element?(view, row(key) <> "-toggle[aria-expanded=true]")
      id = "recorded-" <> NodeGroups.dom_id(key)
      assert_push_event(view, "reveal-row", %{id: ^id})

      view = open("/browse/systems?system=other&node=lab")
      assert length(names(view)) == 50
      refute has_element?(view, "[aria-expanded=true]")
    end

    test "with many recordings shows the last 20 at first" do
      for i <- 1..23, do: session("lab", gas(), [{i * 10, i * 10 - 1}])
      view = open("/browse/systems?system=gas1&node=lab")

      count = fn ->
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[data-recording]")
        |> Enum.count()
      end

      assert count.() == 20
      view |> element("#more-recordings") |> render_click()
      settle(view)
      assert count.() == 23
      refute has_element?(view, "[data-recording]:not([href*='/systems/gas1'])")
    end
  end

  describe "a system without a view" do
    test "is marked, and its sessions lead to the recordings of the node" do
      # the last session has the module that the view needs, the older not
      old = session("lab", gas(), [{100, 90}], ["value"])
      new = session("lab", gas(), [{80, 70}])

      node =
        session("lab", %{"heating" => system(%{"current" => "cur"}, "Heating:0")}, [{60, 50}])

      {gas1, heating} = {own("lab", "gas1"), own("lab", "heating")}

      view = open(RecordedSystems.path(gas1))
      assert has_element?(view, row(heating) <> "[data-no-view] [data-mark]", "no view")
      refute has_element?(view, row(gas1) <> "[data-no-view]")

      refute has_element?(view, recording(gas1, new.uuid) <> " [data-mark]")
      assert has_element?(view, recording(gas1, old.uuid) <> " [data-mark]", "no view")
      assert has_element?(view, recording(gas1, old.uuid) <> "[href='/browse/node/#{old.uuid}']")

      toggle(view, heating)

      assert has_element?(
               view,
               recording(heating, node.uuid) <> "[href='/browse/node/#{node.uuid}']"
             )
    end

    test "opens a subsystem that has one instead" do
      systems = Map.merge(gas("supply"), %{"rack" => system(%{"slot" => "supply"}, "Rack:0")})
      node = session("lab", systems, [{9, 8}])
      rack = own("lab", "rack")
      view = open(RecordedSystems.path(rack))
      refute has_element?(view, "[data-mark]")
      assert has_element?(view, recording(rack, node.uuid) <> "[href$='/systems/supply']")
    end

    test "gets one with new definitions, without a reload" do
      panel = %{"panel" => system(%{"main" => "cur"}, "Panel:0")}
      node = session("lab", panel, [{9, 8}])
      a = session("a", panel, [{9, 8}])
      # a distributed one with a declared system of its own type
      session = session("b", %{"far" => system(%{"main" => "cur"}, "Panel:0")}, [{9, 8}])
      remember("far", [session])
      {own, far} = {own("lab", "panel"), {:distributed, "far"}}

      view = open(RecordedSystems.path(own))

      for key <- [own, far, own("a", "panel")],
          do: assert(has_element?(view, row(key) <> "[data-no-view]"))

      put_env(:systems, [ViewOnly])

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        Topics.system_definitions(),
        {:system_definitions, 1}
      )

      settle(view)
      refute has_element?(view, "[data-no-view]")
      assert has_element?(view, recording(own, node.uuid) <> "[href$='/systems/panel']")
      assert a.uuid != node.uuid
    end

    test "is not said of one that has no recordings" do
      node = session("a", %{"far" => system(%{}, "Heating:0")}, [])
      remember("far", [node])
      view = open("/browse/systems?system=far")
      refute has_element?(view, "[data-mark]")
      assert has_element?(view, "[data-no-recordings]")
    end
  end

  test "a distributed system is judged by its own systems, not by others of its nodes" do
    # a view for `solo` only
    other =
      Map.merge(gas("solo"), %{
        "far" => system(%{"X" => "bare"}, "Heating:0"),
        "bare" => system(%{}, "Bare:0")
      })

    remember("far", [session("a", other, [{9, 8}])])
    # a view for a subsystem only, though no session has its modules
    part = %{"near" => system(%{"X" => "axis"}, "Heating:0"), "axis" => system(%{})}
    remember("near", [session("b", part, [{9, 8}], [])])

    view = open()
    assert has_element?(view, row({:distributed, "far"}) <> "[data-no-view]")
    refute has_element?(view, row({:distributed, "near"}) <> "[data-no-view]")
  end

  test "what is stored after its event shows with the next read by time" do
    put_env(:recorded_systems_read_ms, 50)
    node = session("lab", gas(), [])
    view = open()
    key = own("lab", "gas1")
    send(view.pid, {:node_services_ready, {~c"h", 1}, node.uuid})
    settle(view)
    refute has_element?(view, row(key) <> " [data-now]")

    span = record_span!(node, ago(1), nil, alive_until: DateTime.utc_now())
    eventually(fn -> has_element?(view, row(key) <> " [data-now]") end)

    SecantService.SecNodes.record_span!(%{
      id: span.id,
      sec_node_id: node.uuid,
      started_at: span.started_at,
      alive_until: DateTime.utc_now(),
      ended_at: DateTime.utc_now(),
      end_reason: :disconnected
    })

    eventually(fn -> not has_element?(view, "[data-now]") end)

    remember("gas1", [node])
    eventually(fn -> has_element?(view, row({:distributed, "gas1"})) end)
    refute has_element?(view, row(key))
  end
end
