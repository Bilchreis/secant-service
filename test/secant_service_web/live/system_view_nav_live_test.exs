defmodule SecantServiceWeb.SystemViewNavLiveTest do
  @moduledoc """
  Navigation of the live system view: tabs for the top-level systems of every
  node, most modules first, the subsystem menu, switching, and how both follow
  nodes starting, stopping and disconnecting.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantService.NodeManager
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.TestSystems.PowerSupply

  @ps ~w(value status target)

  # node A: `magnet` (no view) with two power supplies, and `solo`
  @systems_a %{
    magnet: %{system: "VectorMagnet:0", modules: %{X: "ps_x", Y: "ps_y"}},
    ps_x: %{system: "PowerSupply:0", modules: %{current: "cur_x"}},
    ps_y: %{system: "PowerSupply:0", modules: %{current: "cur_y"}},
    solo: %{system: "PowerSupply:0", modules: %{current: "cur_s"}}
  }
  @modules_a %{"cur_x" => @ps, "cur_y" => @ps, "cur_s" => @ps}

  # node B: `huge` with three power supplies
  @systems_b %{
    huge: %{system: "VectorMagnet:0", modules: %{X: "hx", Y: "hy", Z: "hz"}},
    hx: %{system: "PowerSupply:0", modules: %{current: "cx"}},
    hy: %{system: "PowerSupply:0", modules: %{current: "cy"}},
    hz: %{system: "PowerSupply:0", modules: %{current: "cz"}}
  }
  @modules_b %{"cx" => @ps, "cy" => @ps, "cz" => @ps}

  setup do
    previous = Application.fetch_env(:secant_service, :systems)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Application.put_env(:secant_service, :systems, [PowerSupply])
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    :ok
  end

  defp start(node_id, systems, modules) do
    connect_node(node_id, description(node_id, systems, modules))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  # node B is created after node A, so its address sorts after A's
  defp two_nodes do
    a = unique_node_id()
    b = unique_node_id()
    assert topic(a) < topic(b)
    {a, b}
  end

  defp tab(node_id, name), do: "#system-tab-" <> dom(SystemNav.key(topic(node_id), name))
  defp menu_entry(node_id, name), do: "#subsystem-" <> dom(SystemNav.key(topic(node_id), name))
  defp dom(key), do: SecantServiceWeb.SystemViewComponents.SystemNav.dom_id(key)

  defp tab_order(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#system-tabs a[id^=system-tab-]")
    |> LazyHTML.attribute("id")
  end

  defp view_path(node_id, name), do: ~p"/systems/#{topic(node_id)}/#{name}"

  test "a subsystem's view marks its top-level tab and its own menu entry", %{conn: conn} do
    a = unique_node_id()
    start(a, @systems_a, @modules_a)

    {:ok, view, html} = live(conn, view_path(a, "ps_y"))
    # the own node's tabs are in the first render, before other nodes are read
    doc = LazyHTML.from_fragment(html)
    assert doc |> LazyHTML.query(tab(a, "magnet")) |> Enum.count() == 1
    assert doc |> LazyHTML.query(tab(a, "solo")) |> Enum.count() == 1

    assert has_element?(view, tab(a, "magnet") <> "[aria-current=page]")
    refute has_element?(view, tab(a, "solo") <> "[aria-current=page]")
    # two power supplies first: magnet binds 2 modules, solo 1
    assert tab_order(view) == [
             String.trim_leading(tab(a, "magnet"), "#"),
             String.trim_leading(tab(a, "solo"), "#")
           ]

    # the menu: magnet as a label, its power supplies as links
    assert has_element?(view, "#subsystem-menu span" <> menu_entry(a, "magnet"))
    assert has_element?(view, "#subsystem-menu a" <> menu_entry(a, "ps_x"))

    assert has_element?(
             view,
             "#subsystem-menu a" <> menu_entry(a, "ps_y") <> "[aria-current=page]"
           )

    refute has_element?(view, "#subsystem-menu " <> menu_entry(a, "solo"))
  end

  test "switching with a tab and with the menu", %{conn: conn} do
    a = unique_node_id()
    start(a, @systems_a, @modules_a)
    {:ok, view, _html} = live(conn, view_path(a, "solo"))
    assert has_element?(view, tab(a, "solo") <> "[aria-current=page]")
    # with only itself to open it has no menu
    refute has_element?(view, "#subsystem-menu")

    # a viewless top-level system opens its first subsystem with a view
    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element(tab(a, "magnet")) |> render_click()

    assert to == view_path(a, "ps_x")

    {:ok, view, _html} = live(conn, to)

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element(menu_entry(a, "ps_y")) |> render_click()

    assert to == view_path(a, "ps_y")
  end

  test "other nodes' tabs, most modules first, follow their nodes", %{conn: conn} do
    {a, b} = two_nodes()
    start(a, @systems_a, @modules_a)
    start(b, @systems_b, @modules_b)

    {:ok, view, _html} = live(conn, view_path(a, "solo"))
    render_async(view, 2_000)

    # huge (3 modules, on the later node) before magnet (2) and solo (1)
    assert tab_order(view) ==
             Enum.map(
               [tab(b, "huge"), tab(a, "magnet"), tab(a, "solo")],
               &String.trim_leading(&1, "#")
             )

    # a disconnect marks the tab
    state = node_state(b, description(b, @systems_b, @modules_b))
    broadcast("state_change", {:state_change, topic(b), %{state | state: :disconnected}})
    eventually(fn -> has_element?(view, tab(b, "huge") <> "[data-connected=false]") end)

    # its services stop: the tab goes
    remove_node(b)
    assert :ok = NodeManager.sync_nodes!()
    assert_receive {:node_services_stopped, ^b}, 5_000
    eventually(fn -> not has_element?(view, tab(b, "huge")) end)

    # it comes back: the tab appears at the front without a reload
    start(b, @systems_b, @modules_b)
    eventually(fn -> List.first(tab_order(view)) == String.trim_leading(tab(b, "huge"), "#") end)
  end

  for helper <- [SystemNav.Cache, SecantServiceWeb.DistributedSystems] do
    test "a page opens while #{inspect(helper)} is down", %{conn: conn} do
      {a, b} = two_nodes()
      start(a, @systems_a, @modules_a)
      start(b, @systems_b, @modules_b)
      :ok = Supervisor.terminate_child(SecantService.Supervisor, unquote(helper))
      on_exit(fn -> Supervisor.restart_child(SecantService.Supervisor, unquote(helper)) end)

      {:ok, view, _html} = live(conn, view_path(a, "solo"))
      render_async(view, 2_000)
      assert has_element?(view, tab(a, "solo"))
      assert has_element?(view, tab(b, "huge"))
    end
  end

  describe "several nodes of one equipment id" do
    # another node of the lab: the same description and equipment id
    defp start_lab(node_id) do
      raw = %{description(node_id, @systems_a, @modules_a) | equipment_id: "lab"}
      state = connect_node(node_id, raw)
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      state
    end

    defp node_entry(node_id, name),
      do: "#system-node-" <> dom(SystemNav.key(topic(node_id), name))

    defp close(node_id) do
      NodeManager.close_nodes([node_id])
      assert_receive {:nodes_closed, %{closed: [^node_id]}}, 5_000
    end

    test "share a tab, which opens the connected one from a stale one", %{conn: conn} do
      {old, new} = two_nodes()
      disconnect_node(start_lab(old))
      start_lab(new)

      {:ok, view, _html} = live(conn, view_path(old, "ps_y"))
      render_async(view, 2_000)
      assert length(tab_order(view)) == 2

      # shows the node on screen, marked also from a subsystem
      stale = tab(old, "magnet")
      assert has_element?(view, stale <> "[aria-current=page][data-connected=false]")
      assert has_element?(view, stale <> " [data-online-hint]", "1 online")
      assert has_element?(view, node_entry(old, "magnet") <> "[aria-current=true]")

      assert {:error, {:live_redirect, %{to: to}}} = view |> element(stale) |> render_click()
      assert to == view_path(new, "ps_x")
    end

    test "are told apart by the address when both are online", %{conn: conn} do
      {one, other} = two_nodes()
      start_lab(one)
      state = start_lab(other)

      {:ok, view, _html} = live(conn, view_path(one, "ps_y"))
      render_async(view, 2_000)
      eventually(fn -> has_element?(view, "#system-node", topic(one)) end)

      disconnect_node(state)
      eventually(fn -> not has_element?(view, "#system-node", topic(one)) end)
    end

    test "are listed in the dropdown, which opens the tab's system on them", %{conn: conn} do
      {old, new} = two_nodes()
      disconnect_node(start_lab(old), ~U[2026-01-01 14:32:00Z])
      start_lab(new)

      {:ok, view, _html} = live(conn, view_path(new, "ps_y"))
      render_async(view, 2_000)

      entry = node_entry(old, "magnet")
      eventually(fn -> has_element?(view, entry, "disconnected since 01.01.2026 14:32") end)
      assert {:error, {:live_redirect, %{to: to}}} = view |> element(entry) |> render_click()
      # magnet has no view of its own
      assert to == view_path(old, "ps_x")
    end

    test "one connecting leaves the view on screen", %{conn: conn} do
      {old, new} = two_nodes()
      disconnect_node(start_lab(old))
      {:ok, view, _html} = live(conn, view_path(old, "solo"))
      refute has_element?(view, "#system-tabs details")

      start_lab(new)
      eventually(fn -> has_element?(view, tab(old, "solo") <> " [data-online-hint]") end)
      assert has_element?(view, tab(old, "solo") <> "[aria-current=page]")
      refute has_element?(view, tab(new, "solo"))
    end

    test "one closed leaves the dropdown, the one on screen stays", %{conn: conn} do
      {old, new} = two_nodes()
      disconnect_node(start_lab(old))
      state = start_lab(new)
      {:ok, view, _html} = live(conn, view_path(new, "solo"))
      eventually(fn -> has_element?(view, node_entry(old, "solo")) end)

      close(old)
      eventually(fn -> not has_element?(view, node_entry(old, "solo")) end)
      refute has_element?(view, "#system-tabs details")

      disconnect_node(state)
      close(new)
      render(view)
      assert has_element?(view, tab(new, "solo") <> "[aria-current=page][data-connected=false]")
    end
  end

  test "the own node's tabs stay when its services stop", %{conn: conn} do
    a = unique_node_id()
    start(a, @systems_a, @modules_a)
    {:ok, view, _html} = live(conn, view_path(a, "solo"))

    remove_node(a)
    assert :ok = NodeManager.sync_nodes!()
    assert_receive {:node_services_stopped, ^a}, 5_000
    render(view)

    assert has_element?(view, tab(a, "solo") <> "[aria-current=page]")
  end

  test "the header: one row with the whole description, and the screen buttons", %{conn: conn} do
    a = unique_node_id()
    text = "The power supply of the solo magnet, " <> String.duplicate("a long story ", 20)
    start(a, put_in(@systems_a, [:solo, :description], text), @modules_a)

    {:ok, view, _html} = live(conn, view_path(a, "solo"))
    header = "#system-header[phx-hook=ViewBars]"
    assert has_element?(view, "#{header} [data-description]", String.trim(text))
    assert has_element?(view, header, topic(a))
    assert has_element?(view, "#{header} #open-rail[popovertarget=system-rail]")
    assert has_element?(view, "#system-rail[popover] #system-tabs")

    assert has_element?(view, "#{header} #view-scale-fit[phx-hook=ViewChoice]", "Fit")
    assert has_element?(view, "#{header} #view-scale-full[phx-hook=ViewChoice]", "100 %")
    assert has_element?(view, "#{header} #view-fullscreen[phx-hook=Fullscreen][aria-label]")
  end

  test "a page without a view still shows the tabs", %{conn: conn} do
    {a, b} = two_nodes()
    start(a, @systems_a, @modules_a)
    start(b, @systems_b, @modules_b)

    {:ok, view, _html} = live(conn, view_path(a, "nope"))
    render_async(view, 2_000)

    assert has_element?(view, "#system-unavailable")
    assert has_element?(view, tab(b, "huge"))
    assert has_element?(view, tab(a, "solo"))
    assert has_element?(view, "#open-rail[popovertarget=system-rail]")
    refute has_element?(view, "#system-tabs [aria-current=page]")
    refute has_element?(view, "#subsystem-menu")
  end

  test "navigating back and forth renders all nodes' tabs on the first render without pop-in", %{
    conn: conn
  } do
    {a, b} = two_nodes()
    start(a, @systems_a, @modules_a)
    start(b, @systems_b, @modules_b)

    # Explicitly ensure both nodes are warm in ETS before testing warm navigation
    assert {:ok, _} = SystemNav.Cache.fetch_node(a)
    assert {:ok, _} = SystemNav.Cache.fetch_node(b)

    expected =
      Enum.map([tab(b, "huge"), tab(a, "magnet"), tab(a, "solo")], &String.trim_leading(&1, "#"))

    # Even the very first visit renders every tab synchronously in the initial HTML
    {:ok, view, html} = live(conn, view_path(a, "solo"))

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#system-tabs a[id^=system-tab-]")
           |> LazyHTML.attribute("id") == expected

    # Click to the other node's system view: initial HTML already has every tab in sorted order
    assert {:error, {:live_redirect, %{to: to_b}}} =
             view |> element(tab(b, "huge")) |> render_click()

    {:ok, view_b, html_b} = live(conn, to_b)

    assert html_b
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#system-tabs a[id^=system-tab-]")
           |> LazyHTML.attribute("id") == expected

    assert has_element?(view_b, tab(b, "huge") <> "[aria-current=page]")

    # Click back to node A: again all tabs are present in the very first render
    assert {:error, {:live_redirect, %{to: to_a}}} =
             view_b |> element(tab(a, "solo")) |> render_click()

    {:ok, view_a, html_a} = live(conn, to_a)

    assert html_a
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#system-tabs a[id^=system-tab-]")
           |> LazyHTML.attribute("id") == expected

    assert has_element?(view_a, tab(a, "solo") <> "[aria-current=page]")
  end

  test "cold cache or config_key change falls back to async fetch and refreshes ETS", %{
    conn: conn
  } do
    {a, b} = two_nodes()
    start(a, @systems_a, @modules_a)
    start(b, @systems_b, @modules_b)
    assert {:ok, _} = SystemNav.Cache.fetch_node(b)

    # Change configured systems without broadcasting :system_definitions -> config_key changes
    Application.put_env(:secant_service, :systems, [])
    assert {cached, missing} = SystemNav.Cache.snapshot(exclude: a)
    assert cached == %{}
    assert b in missing

    # Opening the view while uncached under [] fetches asynchronously and caches empty entries
    {:ok, view_empty, _html} = live(conn, view_path(a, "solo"))
    render_async(view_empty, 2_000)
    refute has_element?(view_empty, tab(b, "huge"))
    assert {%{^b => {_uuid, []}}, []} = SystemNav.Cache.snapshot(exclude: a)

    # Restore PowerSupply -> cache miss again -> async fetch repopulates ETS and shows huge
    Application.put_env(:secant_service, :systems, [PowerSupply])
    assert SystemNav.Cache.snapshot(exclude: a) == {%{}, [b]}

    {:ok, view, _html} = live(conn, view_path(a, "solo"))
    render_async(view, 2_000)

    assert has_element?(view, tab(b, "huge"))
    assert {%{^b => {_uuid, [_ | _]}}, []} = SystemNav.Cache.snapshot(exclude: a)
  end
end
