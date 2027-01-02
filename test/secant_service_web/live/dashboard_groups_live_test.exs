defmodule SecantServiceWeb.DashboardGroupsLiveTest do
  @moduledoc """
  The dashboard's node list: one button per equipment id, choosing, hiding and
  closing its nodes, and how pages follow a closed node.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  alias SecantService.NodeGroups

  @modules %{"temp" => ["value", "status"]}
  @noon ~U[2026-01-01 12:00:00Z]

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    :ok
  end

  defp start(equipment_id, node_id \\ unique_node_id()) do
    state = connect_node(node_id, raw_description(equipment_id, @modules))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    state
  end

  defp stale(equipment_id, minutes \\ 0),
    do: disconnect_node(start(equipment_id), DateTime.add(@noon, minutes, :minute))

  defp close_one(state), do: "[id='close-nodes-one-#{state.pubsub_topic}']"

  # known to the client, but never connected: no description, no services
  defp never_connected do
    node_id = unique_node_id()
    state = node_state(node_id, raw_description("eq", @modules))
    state = %{state | state: :disconnected, equipment_id: nil, description: nil, uuid: nil}
    start_supervised!({FakeNodeStatem, {node_id, state, []}})
    state
  end

  # Waits for the history queries of the page (see DashboardLiveTest)
  defp open(conn, state \\ nil) do
    query = if state, do: "?node=#{state.pubsub_topic}", else: ""
    {:ok, view, _html} = live(conn, "/dashboard" <> query)
    render_async(view)
    view
  end

  defp group_id(equipment_id), do: NodeGroups.dom_id({:equipment, equipment_id})
  defp group(equipment_id), do: "#node-group-" <> group_id(equipment_id)
  defp button(state), do: "[id='node-tab-#{state.pubsub_topic}']"
  defp entry(state), do: "[id='node-entry-#{state.pubsub_topic}']"
  defp close_entry(state), do: "[id='close-node-#{state.pubsub_topic}']"

  defp click(view, selector) do
    view |> element(selector) |> render_click()
    render_async(view)
    view
  end

  defp on_screen?(view, state), do: has_element?(view, "[id='uuid-#{state.uuid}']")

  defp addresses(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("data-address")
  end

  describe "node list" do
    test "has one button per equipment id, opening the online node", %{conn: conn} do
      [old, older] = [stale("lab", 5), stale("lab", 1)]
      online = start("lab")
      other = start("other")
      view = open(conn, other)

      assert has_element?(view, group("lab") <> " > button" <> button(online))
      refute has_element?(view, button(old))
      refute has_element?(view, button(other) <> " ~ .dropdown")

      # from another group
      click(view, button(online))
      assert on_screen?(view, online)
      assert has_element?(view, button(online) <> "[aria-current=true]")

      # an older one, from the dropdown
      assert addresses(view, group("lab") <> " li") ==
               Enum.map([online, old, older], & &1.pubsub_topic)

      click(view, entry(older))
      assert on_screen?(view, older)
      assert has_element?(view, button(older) <> "[aria-current=true]")
      assert has_element?(view, button(older) <> " [data-online-hint]", "1 online")
      assert has_element?(view, entry(older) <> "[aria-current=true]", "01.01.2026 12:01")

      # and back with the group's button, from a stale one of the group
      click(view, button(older))
      assert on_screen?(view, online)
    end

    test "nodes without an equipment id are apart until they send one", %{conn: conn} do
      lab = start("lab")
      [a, b] = [never_connected(), never_connected()]
      view = open(conn, lab)
      assert has_element?(view, button(a), a.pubsub_topic)
      assert has_element?(view, button(b), b.pubsub_topic)

      update_node(%{a | equipment_id: "lab", state: :initialized})
      render(view)
      refute has_element?(view, button(a))
      assert has_element?(view, group("lab") <> " " <> entry(a))
    end

    test "a node of the group coming online leaves the stale one on screen", %{conn: conn} do
      old = stale("lab")
      view = open(conn, old)
      refute has_element?(view, "[data-online-hint]")

      start("lab")
      render(view)
      assert on_screen?(view, old)
      assert has_element?(view, button(old) <> " [data-online-hint]", "1 online")
    end

    test "opens on the online node", %{conn: conn} do
      for minute <- 1..3, do: stale("lab", minute)
      online = start("lab")
      assert conn |> open() |> on_screen?(online)
    end
  end

  describe "hiding" do
    test "covers nodes that join later, and survives switching", %{conn: conn} do
      start("lab")
      [other, another] = [start("other"), start("another")]
      view = open(conn, other)

      click(view, group("lab") <> " > button[aria-label='Hide Lab']")
      refute has_element?(view, group("lab"))

      start("lab")
      click(view, button(another))
      refute has_element?(view, group("lab"))
      assert has_element?(view, "#hidden-nodes-btn", "1 hidden")
      assert has_element?(view, "#hidden-group-" <> group_id("lab"), "2")

      click(view, "#hidden-group-#{group_id("lab")} button")
      assert length(addresses(view, group("lab") <> " li")) == 2
      refute has_element?(view, "#hidden-nodes-btn")
    end

    test "an unknown group changes nothing", %{conn: conn} do
      view = open(conn, start("lab"))
      for id <- ["", "zz", group_id("nope")], do: render_hook(view, "toggle_hidden", %{group: id})
      assert has_element?(view, group("lab"))
      refute has_element?(view, "#hidden-nodes-btn")
    end
  end

  describe "a node that does not answer properly" do
    defp fail_handshake(state, error) do
      update_node(
        Map.merge(state, %{state: :could_not_initialize, active: false, handshake_error: error})
      )
    end

    test "says so above its data, with the error, until it answers", %{conn: conn} do
      state = start("lab")
      view = open(conn, state)
      refute has_element?(view, "#stale-banner")

      disconnect_node(state)
      assert has_element?(view, "#stale-banner", "Node disconnected.")
      refute has_element?(view, "#handshake-error")

      fail_handshake(state, %{class: "InternalError", text: "still starting"})
      assert has_element?(view, "#stale-banner", "does not answer properly")
      assert has_element?(view, "#handshake-error", "InternalError: still starting.")
      assert has_element?(view, "#handshake-error", "asked again until it answers")

      # an error without words is none
      for error <- [%{class: "", text: "."}, nil] do
        fail_handshake(state, error)
        assert has_element?(view, "#handshake-error", "sends no description")
      end

      refute has_element?(view, "#handshake-error", "InternalError")

      update_node(state)
      refute has_element?(view, "#stale-banner")
      assert on_screen?(view, state)
    end

    test "is shown with its data and state at once while it is asked again", %{conn: conn} do
      state = start("lab")
      # published before the page is opened, and not again
      fail_handshake(state, %{class: "InternalError", text: "still starting"})
      SecantService.FakeNodeStatem.hold(state.node_id, :get_state)
      view = open(conn)
      assert on_screen?(view, state)
      assert has_element?(view, "#handshake-error", "still starting")
    end

    test "is connecting, with its data, while it has not answered yet", %{conn: conn} do
      state = start("lab")
      disconnect_node(state)
      SecantService.FakeNodeStatem.handshake(state.node_id)
      view = open(conn)
      assert on_screen?(view, state)
      assert has_element?(view, "#stale-banner", "Reconnecting to the node.")
      refute has_element?(view, "#close-disconnected-btn")
    end

    test "says so in the connection steps while it has no data", %{conn: conn} do
      node = Map.put(never_connected(), :idn, %{version: "v1.0"})
      view = open(conn, node)
      failed = ~s(#handshake-step-describe[data-status="failed"])

      fail_handshake(node, %{class: "InternalError", text: "still starting"})
      assert has_element?(view, failed, "InternalError: still starting. It is asked again.")

      fail_handshake(node, nil)
      assert has_element?(view, failed, "did not answer the describe request")

      update_node(Map.merge(node, %{state: :initialized, handshake_error: nil}))
      refute has_element?(view, failed)
    end
  end

  test "a node that the client has given up is gone", %{conn: conn} do
    other = start("lab")
    # connected by hand, and lost before it said what it is
    node = update_node(%{never_connected() | state: :connected})
    view = open(conn, other)
    assert has_element?(view, button(node))

    remove_node(node.node_id)
    broadcast("new_node", {:new_node, node.pubsub_topic, :connection_failed})
    refute has_element?(view, button(node))
  end

  describe "asking before nodes are closed" do
    test "nothing to close, no button", %{conn: conn} do
      state = start("lab")
      paused = start("lab")
      update_node(%{paused | active: false})
      view = open(conn, state)

      refute has_element?(view, "#close-disconnected-btn")
      refute has_element?(view, "[phx-click=ask_close]")
      # a forged event asks nothing
      render_hook(view, "ask_close", %{"node" => state.pubsub_topic})
      refute has_element?(view, "#close-nodes-request")
    end

    test "one node, from its entry", %{conn: conn} do
      old = stale("lab")
      view = open(conn, start("lab"))

      click(view, close_entry(old))
      assert has_element?(view, "#close-nodes-modal[data-show=true]")
      assert has_element?(view, "#close-nodes-name", old.pubsub_topic)
      assert has_element?(view, "#close-nodes-retention", "30 days")

      click(view, "#close-nodes-cancel")
      refute has_element?(view, "#close-nodes-request")
      # cancelled, so a late confirmation does nothing either
      render_hook(view, "confirm_close", %{})
      flush_node_manager()
      refute_receive {:node_closed, _}, 200
      assert has_element?(view, entry(old))
    end

    test "the node on screen, from the banner or the notice", %{conn: conn} do
      old = stale("lab")
      view = open(conn, old)
      click(view, "#stale-banner #close-node-btn")
      assert has_element?(view, "#close-nodes-name", old.pubsub_topic)

      dead = never_connected()
      view = open(conn, dead)
      click(view, "#node-unavailable #close-node-btn")
      assert has_element?(view, "#close-nodes-name", dead.pubsub_topic)
    end

    test "a group, and all nodes with hidden ones included", %{conn: conn} do
      online = start("lab")
      for _ <- 1..2, do: stale("lab")
      for _ <- 1..3, do: stale("gas")
      never_connected()
      view = open(conn, online)

      click(view, "#close-group-" <> group_id("lab"))
      assert has_element?(view, "#close-nodes-confirm", "Close 2 nodes")
      assert has_element?(view, "#close-nodes-counts [data-equipment-id=lab]", "2")
      refute has_element?(view, "#close-nodes-counts [data-equipment-id=gas]")
      refute has_element?(view, "#close-nodes-hidden")
      click(view, "#close-nodes-cancel")

      click(view, group("gas") <> " > button[aria-label='Hide Gas']")
      click(view, "#close-disconnected-btn")
      assert has_element?(view, "#close-nodes-confirm", "Close 6 nodes")
      assert has_element?(view, "#close-nodes-counts [data-equipment-id=lab]", "2")
      assert has_element?(view, "#close-nodes-counts [data-equipment-id=gas]", "3")
      assert has_element?(view, "#close-nodes-counts", "Not identified yet")
      assert has_element?(view, "#close-nodes-hidden", "3 of these are hidden")
    end

    test "a single node that is hidden, also when it is the last one left", %{conn: conn} do
      online = start("lab")
      stale("gas")
      view = open(conn, online)

      click(view, group("gas") <> " > button[aria-label='Hide Gas']")
      click(view, "#close-disconnected-btn")
      assert has_element?(view, "#close-nodes-hidden", "It is hidden in the node list.")
      click(view, "#close-nodes-cancel")

      shown = stale("lab")
      eventually(fn -> has_element?(view, close_entry(shown)) end)
      click(view, "#close-disconnected-btn")
      assert has_element?(view, "#close-nodes-hidden", "1 of these is hidden")
      click(view, close_one(shown))
      eventually(fn -> not has_element?(view, close_one(shown)) end)
      assert has_element?(view, "#close-nodes-hidden", "It is hidden in the node list.")
      flush_node_manager()
    end

    test "its rows list the addresses and when each node disconnected", %{conn: conn} do
      online = start("lab")
      [first, second] = for _ <- 1..2, do: stale("lab")
      dead = never_connected()
      view = open(conn, online)
      click(view, "#close-disconnected-btn")

      lab = "#close-nodes-group-" <> group_id("lab")

      for %{pubsub_topic: address} = state <- [first, second] do
        row = "#{lab} [data-address='#{address}']"
        assert has_element?(view, row, address)

        assert has_element?(
                 view,
                 "#{row} time[datetime='#{DateTime.to_iso8601(state.disconnected_at)}']"
               )
      end

      refute has_element?(view, "#{lab} [data-address='#{online.pubsub_topic}']")

      assert has_element?(
               view,
               "#close-nodes-group-unidentified [data-address='#{dead.pubsub_topic}']",
               "never connected"
             )
    end
  end

  describe "closing" do
    test "leaves the online nodes, and says how many were closed", %{conn: conn} do
      online = start("lab")
      old = for _ <- 1..3, do: stale("lab")
      view = open(conn, online)

      click(view, "#close-disconnected-btn")
      click(view, "#close-nodes-confirm")

      eventually(fn -> has_element?(view, "#flash-info", "Closed 3 nodes.") end)
      for state <- old, do: refute(has_element?(view, entry(state)))
      assert on_screen?(view, online)
      refute has_element?(view, "#close-disconnected-btn")
      refute has_element?(view, group("lab") <> " .dropdown")
    end

    test "only what was confirmed, and only while still disconnected", %{conn: conn} do
      online = start("lab")
      [gone, back] = [stale("lab"), stale("lab")]
      view = open(conn, online)
      click(view, "#close-disconnected-btn")

      # one reconnects and another disconnects while the dialog is open
      update_node(%{back | state: :initialized, disconnected_at: nil})
      late = start("lab")
      disconnect_node(late)
      click(view, "#close-nodes-confirm")

      kept = "Kept open, no longer disconnected: #{back.pubsub_topic}."

      eventually(fn ->
        has_element?(view, "#flash-info", "Closed #{gone.pubsub_topic}. #{kept}")
      end)

      refute has_element?(view, entry(gone))
      assert has_element?(view, entry(back))
      assert has_element?(view, entry(late))
      assert NodeSupervisor.services_running?(back.node_id)
      assert NodeSupervisor.services_running?(late.node_id)
    end

    test "single nodes from the dialog, which stays open for the others", %{conn: conn} do
      online = start("lab")
      [first, back, last] = for _ <- 1..3, do: stale("lab")
      view = open(conn, online)
      click(view, "#close-disconnected-btn")
      assert has_element?(view, "#close-nodes-cancel", "Cancel")

      click(view, close_one(first))
      eventually(fn -> not has_element?(view, close_one(first)) end)
      assert has_element?(view, "#close-nodes-confirm", "Close 2 nodes")
      assert has_element?(view, "#close-nodes-cancel", "Done")
      refute has_element?(view, entry(first))

      # one that reconnected is kept, and no longer asked about
      update_node(%{back | state: :initialized, disconnected_at: nil})
      click(view, close_one(back))
      eventually(fn -> not has_element?(view, close_one(back)) end)
      assert has_element?(view, entry(back))
      assert NodeSupervisor.services_running?(back.node_id)
      assert has_element?(view, close_one(last))

      # an address the dialog does not list
      render_click(view, "close_one", %{"node" => online.pubsub_topic})

      click(view, close_one(last))
      eventually(fn -> not has_element?(view, "#close-nodes-request") end)
      assert has_element?(view, "#close-nodes-modal[data-show=false]")
      assert NodeSupervisor.services_running?(online.node_id)
      flush_node_manager()
    end

    test "the rows of the dialog keep their order while nodes are closed", %{conn: conn} do
      view = open(conn, start("lab"))
      [first, _] = for _ <- 1..2, do: stale("xray")
      stale("gas")
      eventually(fn -> has_element?(view, "#close-disconnected-btn", "(3)") end)
      click(view, "#close-disconnected-btn")

      # xray comes first with 2 nodes, and stays there with 1
      click(view, close_one(first))
      eventually(fn -> not has_element?(view, close_one(first)) end)
      assert has_element?(view, "#close-nodes-counts > [data-equipment-id=xray]:first-child", "1")
      flush_node_manager()
    end

    test "a node closed from another page leaves the dialog", %{conn: conn} do
      online = start("lab")
      [first, second] = for _ <- 1..2, do: stale("lab")
      [view, other] = [open(conn, online), open(conn, online)]
      click(view, "#close-disconnected-btn")

      click(other, close_entry(first))
      click(other, "#close-nodes-confirm")

      eventually(fn -> not has_element?(view, close_one(first)) end)
      assert has_element?(view, close_one(second))
      flush_node_manager()
    end

    test "every page follows; one showing the node switches to its group", %{conn: conn} do
      old = stale("lab")
      [online, other] = [start("lab"), start("other")]
      showing = open(conn, old)
      closing = open(conn, other)

      click(closing, close_entry(old))
      click(closing, "#close-nodes-confirm")

      eventually(fn -> on_screen?(showing, online) end)
      render_async(showing)
      assert has_element?(showing, "#flash-info", "Node #{old.pubsub_topic} was closed.")
      refute has_element?(showing, entry(old))

      assert on_screen?(closing, other)
      refute has_element?(closing, entry(old))
    end

    test "what became of the closed node is still said when another goes too", %{conn: conn} do
      [old, another, online] = [stale("lab"), stale("gas"), start("lab")]
      view = open(conn, old)

      send(view.pid, {:node_closed, old.node_id})
      send(view.pid, {:nodes_closed, %{closed: [old.node_id], kept: []}})
      send(view.pid, {:node_closed, another.node_id})

      eventually(fn -> on_screen?(view, online) end)
      render_async(view)
      assert has_element?(view, "#flash-info", "Closed #{old.pubsub_topic}.")
    end

    test "the node on screen, with none left of its group, opens the default", %{conn: conn} do
      old = stale("lab")
      other = start("other")
      view = open(conn, old)

      click(view, "#stale-banner #close-node-btn")
      click(view, "#close-nodes-confirm")

      eventually(fn -> on_screen?(view, other) end)
      render_async(view)
      assert has_element?(view, "#flash-info", "Closed #{old.pubsub_topic}.")
    end

    test "the last node leaves the form to connect one", %{conn: conn} do
      old = stale("lab")
      view = open(conn, old)

      click(view, "#stale-banner #close-node-btn")
      click(view, "#close-nodes-confirm")

      eventually(fn -> has_element?(view, "#connect-node-empty-form") end)
      refute on_screen?(view, old)

      # a node that connects then is shown
      new = start("lab")
      eventually(fn -> on_screen?(view, new) end)
      render_async(view)
    end

    # logs the services going down
    @tag :capture_log
    test "a crash of the services keeps the node in the list", %{conn: conn} do
      state = start("lab")
      view = open(conn, state)
      Supervisor.stop(NodeSupervisor.get_services_pid(state.node_id), :shutdown)
      node_id = state.node_id
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      render_async(view)
      assert has_element?(view, button(state))
    end
  end

  test "connecting by hand works however many nodes are listed", %{conn: conn} do
    for i <- 1..60 do
      id = {~c"10.0.0.#{i}", 1}
      raw = raw_description("lab", @modules)
      state = %{node_state(id, raw) | state: :disconnected, description: nil, uuid: nil}
      start_supervised!({FakeNodeStatem, {id, state, []}})
    end

    view = open(conn)
    render_hook(view, "connect-node", %{"host" => "127.0.0.1", "port" => "1"})
    # tries, and fails since nothing listens there
    eventually(fn -> has_element?(view, "#flash-error", "Could not connect to 127.0.0.1:1") end)
  end

  test "connects to nothing before the known nodes are there", %{conn: conn} do
    view = open(conn)
    :ok = Supervisor.terminate_child(SecantService.Recording, SecantService.NodeSupervisor)

    on_exit(fn ->
      Supervisor.restart_child(SecantService.Recording, SecantService.NodeSupervisor)
    end)

    for {event, params} <- [
          {"connect-node", %{"host" => "127.0.0.1", "port" => "1"}},
          {"trigger-node-scan", %{}},
          {"open_connect_modal", %{}}
        ] do
      render_hook(view, "lv:clear-flash", %{"key" => "error"})
      render_hook(view, event, params)
      assert has_element?(view, "#flash-error", "still being started")
    end

    refute has_element?(view, "#connect-node-modal")
    assert SecantClient.NodeSupervisor.remembered() == []
  end
end
