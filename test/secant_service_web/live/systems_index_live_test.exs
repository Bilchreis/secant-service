defmodule SecantServiceWeb.SystemsIndexLiveTest do
  @moduledoc """
  The Systems page: the systems of every node with running services, their
  subsystems, which have a view, and how the page follows nodes and
  definition loads.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantServiceWeb.TestSystems.PowerSupply

  setup do
    previous = Application.get_env(:secant_service, :systems)
    on_exit(fn -> Application.put_env(:secant_service, :systems, previous) end)
    Application.put_env(:secant_service, :systems, [PowerSupply])

    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    :ok
  end

  defp connect_ready(node_id, raw) do
    connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  defp row(address, local_name),
    do: "#system-" <> Base.encode16(address <> "/" <> local_name, case: :lower)

  test "lists the systems of two nodes, with subsystems and views", %{conn: conn} do
    a = unique_node_id()
    b = unique_node_id()
    connect_ready(a, description(a))

    connect_ready(
      b,
      description(b, %{gas1: %{system: "GasManifold:0", modules: %{manifold: "manifold1"}}})
    )

    {:ok, view, _html} = live(conn, ~p"/systems")

    for name <- ~w(mag5t mag5t_x old_ps), do: assert(has_element?(view, row(topic(a), name)))
    assert has_element?(view, row(topic(b), "gas1"))

    # mag5t_x is part of mag5t, and has the PowerSupply view
    assert has_element?(view, row(topic(a), "mag5t_x") <> " [data-parent=mag5t]")
    assert has_element?(view, row(topic(a), "mag5t_x") <> " [data-view-link]")

    assert view |> element(row(topic(a), "mag5t_x") <> " [data-view-link]") |> render() =~
             "/systems/#{URI.encode_www_form(topic(a))}/mag5t_x"

    # no view: an unhandled version, and a system no definition gives a view
    assert has_element?(view, row(topic(a), "old_ps") <> " [data-no-view]")
    assert has_element?(view, row(topic(a), "mag5t") <> " [data-no-view]")
    assert has_element?(view, row(topic(b), "gas1") <> " [data-no-view]")
  end

  test "subsystems are collapsed until their system is expanded", %{conn: conn} do
    a = unique_node_id()
    connect_ready(a, description(a))
    {:ok, view, _html} = live(conn, ~p"/systems")

    magnet = row(topic(a), "mag5t")
    axis = row(topic(a), "mag5t_x")

    assert has_element?(view, magnet <> ":not([hidden])")
    assert has_element?(view, axis <> "[hidden]")
    assert has_element?(view, magnet <> " [data-toggle][aria-expanded=false]")
    # nothing to expand on a system without subsystems
    refute has_element?(view, row(topic(a), "old_ps") <> " [data-toggle]")

    view |> element(magnet <> " [data-toggle]") |> render_click()
    assert has_element?(view, axis <> ":not([hidden])")
    assert has_element?(view, magnet <> " [data-toggle][aria-expanded=true]")

    # still expanded after the node's services restart
    send(view.pid, {:node_services_ready, a, nil})
    assert has_element?(view, axis <> ":not([hidden])")

    view |> element(magnet <> " [data-toggle]") |> render_click()
    assert has_element?(view, axis <> "[hidden]")
  end

  test "a subsystem shared by two systems is listed once", %{conn: conn} do
    node_id = unique_node_id()

    shared =
      Map.put(systems(), :mag6t, %{system: "VectorMagnet:0", modules: %{X: "mag5t_x"}})

    connect_ready(node_id, description(node_id, shared))
    {:ok, view, _html} = live(conn, ~p"/systems")

    names =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("li[data-local-name]")
      |> LazyHTML.attribute("data-local-name")

    assert names == ~w(mag5t mag5t_x mag6t old_ps)
  end

  describe "several nodes of one equipment id" do
    defp start_lab(node_id, systems \\ systems()) do
      state = connect_node(node_id, %{description(node_id, systems) | equipment_id: "lab"})
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      state
    end

    defp section(node_id), do: "section[data-address='#{topic(node_id)}']"

    defp choose(view, node_id) do
      view |> element("[id='systems-node-#{topic(node_id)}']") |> render_click()
    end

    test "have one section, showing the online node", %{conn: conn} do
      [old, online, older] = for _ <- 1..3, do: unique_node_id()
      disconnect_node(start_lab(old), ~U[2026-01-01 14:32:00Z])
      state = start_lab(online)
      disconnect_node(start_lab(older), ~U[2026-01-01 11:05:00Z])

      {:ok, view, _html} = live(conn, ~p"/systems")
      assert has_element?(view, section(online) <> " [data-node-status]", "connected")
      assert has_element?(view, section(online), "3")
      refute has_element?(view, section(old))
      assert has_element?(view, row(topic(online), "mag5t"))
      refute has_element?(view, row(topic(old), "mag5t"))

      # another one comes online, then the shown one goes
      new = unique_node_id()
      start_lab(new)
      assert has_element?(view, section(online))
      disconnect_node(state)
      assert has_element?(view, section(new))
    end

    test "a node whose client process was started again is connecting", %{conn: conn} do
      node_id = unique_node_id()
      state = start_lab(node_id)
      {:ok, view, _html} = live(conn, ~p"/systems")
      assert has_element?(view, section(node_id) <> " [data-node-status]", "connected")

      # all it says before its handshake has ended
      broadcast("new_node", {:new_node, topic(node_id), %{state | state: :connected}})
      assert has_element?(view, section(node_id) <> " [data-node-status]", "connecting")
    end

    test "with none online, shows the last to disconnect", %{conn: conn} do
      [first, last] = for _ <- 1..2, do: unique_node_id()
      disconnect_node(start_lab(first), ~U[2026-01-01 11:05:00Z])
      disconnect_node(start_lab(last), ~U[2026-01-01 14:32:00Z])

      {:ok, view, _html} = live(conn, ~p"/systems")
      assert has_element?(view, section(last) <> " [data-node-status]", "01.01.2026 14:32")
    end

    test "a chosen node stays until it is closed", %{conn: conn} do
      [old, online] = for _ <- 1..2, do: unique_node_id()
      # the old one has a system less
      disconnect_node(start_lab(old, Map.delete(systems(), :old_ps)))
      start_lab(online)
      {:ok, view, _html} = live(conn, ~p"/systems")

      # what is expanded stays expanded on the other node
      view |> element(row(topic(online), "mag5t") <> " [data-toggle]") |> render_click()
      choose(view, old)
      assert has_element?(view, section(old))
      refute has_element?(view, row(topic(old), "old_ps"))
      assert has_element?(view, row(topic(old), "mag5t_x") <> ":not([hidden])")

      assert view |> element(row(topic(old), "mag5t_x") <> " [data-view-link]") |> render() =~
               "/systems/#{URI.encode_www_form(topic(old))}/mag5t_x"

      new = unique_node_id()
      start_lab(new)
      assert has_element?(view, "[id='systems-node-#{topic(new)}']")
      assert has_element?(view, section(old))

      SecantService.NodeManager.close_nodes([old])
      assert_receive {:nodes_closed, %{closed: [^old]}}, 5_000
      assert has_element?(view, section(online))
    end

    test "an unknown node cannot be chosen", %{conn: conn} do
      node_id = unique_node_id()
      start_lab(node_id)
      {:ok, view, _html} = live(conn, ~p"/systems")
      render_hook(view, "choose_node", %{"address" => "h:1"})
      assert has_element?(view, section(node_id))
    end
  end

  test "the section goes when its only node is closed", %{conn: conn} do
    [a, b] = for _ <- 1..2, do: unique_node_id()
    for id <- [a, b], do: connect_ready(id, description(id))
    {:ok, view, _html} = live(conn, ~p"/systems")
    assert has_element?(view, row(topic(a), "mag5t"))

    a |> node_state(description(a)) |> disconnect_node()
    SecantService.NodeManager.close_nodes([a])
    assert_receive {:nodes_closed, %{closed: [^a]}}, 5_000
    refute has_element?(view, "section[data-address='#{topic(a)}']")
    assert has_element?(view, row(topic(b), "mag5t"))
  end

  test "says so when no node declares systems", %{conn: conn} do
    node_id = unique_node_id()
    connect_ready(node_id, description(node_id, nil))

    {:ok, view, _html} = live(conn, ~p"/systems")
    assert has_element?(view, "#systems-empty")
    assert has_element?(view, "#systems-to-dashboard")
  end

  test "a malformed systems property shows no systems and the page renders", %{conn: conn} do
    node_id = unique_node_id()
    connect_ready(node_id, description(node_id, ["PowerSupply"]))

    {:ok, view, _html} = live(conn, ~p"/systems")
    assert has_element?(view, "#systems-empty")
  end

  test "a node that connects appears without a reload", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/systems")
    node_id = unique_node_id()
    connect_ready(node_id, description(node_id))

    eventually(fn -> has_element?(view, row(topic(node_id), "mag5t_x")) end)
  end

  test "follows a definitions load", %{conn: conn} do
    Application.put_env(:secant_service, :systems, [])
    node_id = unique_node_id()
    connect_ready(node_id, description(node_id))

    {:ok, view, _html} = live(conn, ~p"/systems")
    assert has_element?(view, row(topic(node_id), "mag5t_x") <> " [data-no-view]")

    Application.put_env(:secant_service, :systems, [PowerSupply])

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.system_definitions(),
      {:system_definitions, 2}
    )

    eventually(fn ->
      has_element?(view, row(topic(node_id), "mag5t_x") <> " [data-view-link]")
    end)
  end
end
