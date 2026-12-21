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
    |> LazyHTML.query("#system-tabs > a")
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

  test "a top-level system with only itself to open has no menu", %{conn: conn} do
    a = unique_node_id()
    start(a, @systems_a, @modules_a)

    {:ok, view, _html} = live(conn, view_path(a, "solo"))
    assert has_element?(view, tab(a, "solo") <> "[aria-current=page]")
    refute has_element?(view, "#subsystem-menu")
  end

  test "switching with a tab and with the menu", %{conn: conn} do
    a = unique_node_id()
    start(a, @systems_a, @modules_a)
    {:ok, view, _html} = live(conn, view_path(a, "solo"))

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

  test "a page without a view still shows the tabs", %{conn: conn} do
    {a, b} = two_nodes()
    start(a, @systems_a, @modules_a)
    start(b, @systems_b, @modules_b)

    {:ok, view, _html} = live(conn, view_path(a, "nope"))
    render_async(view, 2_000)

    assert has_element?(view, "#system-unavailable")
    assert has_element?(view, tab(b, "huge"))
    assert has_element?(view, tab(a, "solo"))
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
           |> LazyHTML.query("#system-tabs > a")
           |> LazyHTML.attribute("id") == expected

    # Click to the other node's system view: initial HTML already has every tab in sorted order
    assert {:error, {:live_redirect, %{to: to_b}}} =
             view |> element(tab(b, "huge")) |> render_click()

    {:ok, view_b, html_b} = live(conn, to_b)

    assert html_b
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#system-tabs > a")
           |> LazyHTML.attribute("id") == expected

    assert has_element?(view_b, tab(b, "huge") <> "[aria-current=page]")

    # Click back to node A: again all tabs are present in the very first render
    assert {:error, {:live_redirect, %{to: to_a}}} =
             view_b |> element(tab(a, "solo")) |> render_click()

    {:ok, view_a, html_a} = live(conn, to_a)

    assert html_a
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#system-tabs > a")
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
    assert {%{}, missing} = SystemNav.Cache.snapshot(exclude: a)
    assert b in missing

    # Opening the view while uncached under [] fetches asynchronously and caches empty entries
    {:ok, view_empty, _html} = live(conn, view_path(a, "solo"))
    render_async(view_empty, 2_000)
    refute has_element?(view_empty, tab(b, "huge"))
    assert {%{^b => {_uuid, []}}, []} = SystemNav.Cache.snapshot(exclude: a)

    # Restore PowerSupply -> cache miss again -> async fetch repopulates ETS and shows huge
    Application.put_env(:secant_service, :systems, [PowerSupply])
    assert {%{}, [^b]} = SystemNav.Cache.snapshot(exclude: a)

    {:ok, view, _html} = live(conn, view_path(a, "solo"))
    render_async(view, 2_000)

    assert has_element?(view, tab(b, "huge"))
    assert {%{^b => {_uuid, [_ | _]}}, []} = SystemNav.Cache.snapshot(exclude: a)
  end
end
