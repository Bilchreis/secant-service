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
