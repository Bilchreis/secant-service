defmodule SecantServiceWeb.DashboardSystemsLiveTest do
  @moduledoc """
  The way from the dashboard's node header to the system views, for a node
  with systems of its own and parts of systems spread over several nodes.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet}

  @modules %{"dev" => ~w(value status target), "cur" => ~w(value status target)}

  setup do
    previous = Application.fetch_env(:secant_service, :systems)
    Application.put_env(:secant_service, :systems, [PowerSupply, VectorMagnet])

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    {:ok, a: unique_node_id(), b: unique_node_id()}
  end

  # a node's part of `hotel`: the axis `X` with the role `role`
  defp part(hotel, role) do
    axis = :"axis_#{hotel}"

    %{
      hotel => %{system: "VectorMagnet:0", modules: %{X: axis}},
      axis => %{system: "PowerSupply:0", modules: %{role => "dev"}}
    }
  end

  @own %{own1: %{system: "PowerSupply:0", modules: %{current: "cur"}}}

  defp start(node_id, systems) do
    connect_node(node_id, description(node_id, systems, @modules))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  defp assembled(count) do
    eventually(fn ->
      Enum.count(DistributedSystems.list(), &(length(&1.contributors) > 1)) == count
    end)
  end

  defp open(ctx) do
    {:ok, view, _html} = live(ctx.conn, "/dashboard?node=#{topic(ctx.a)}")
    render_async(view, 2_000)
    view
  end

  defp at_node(ctx, name), do: "/systems/#{URI.encode_www_form(topic(ctx.a))}/#{name}"
  defp shared(root), do: "#open-distributed-system-#{root}"

  test "it goes on when they change while no node is on screen", ctx do
    {:ok, view, _html} = live(ctx.conn, "/dashboard")
    send(view.pid, :distributed_systems)
    assert render(view) =~ "dashboard"
  end

  test "own systems have one part, a distributed one another with its root's name", ctx do
    start(ctx.a, Map.merge(@own, part(:hotel1, :current)))
    start(ctx.b, part(:hotel1, :voltage))
    assembled(1)
    view = open(ctx)

    assert has_element?(view, ~s(#open-system-view[href="#{at_node(ctx, "own1")}"]))
    assert has_element?(view, ~s(#{shared("hotel1")}[href="/distributed/hotel1"]))
    assert has_element?(view, shared("hotel1"), "hotel1")

    # in the list of systems, what is only in the part leads to the whole
    assert has_element?(view, ~s(#system-view-link-own1[href="#{at_node(ctx, "own1")}"]))

    assert has_element?(
             view,
             ~s(#system-view-link-axis_hotel1[href="/distributed/hotel1.X"] [data-nodes="2"])
           )

    assert has_element?(view, shared("hotel1") <> " [data-nodes='2']")
    refute has_element?(view, "#system-view-link-own1 [data-nodes]")
  end

  test "a node with nothing of its own has only the distributed system's part", ctx do
    start(ctx.a, part(:hotel1, :current))
    start(ctx.b, part(:hotel1, :voltage))
    assembled(1)
    view = open(ctx)

    refute has_element?(view, "#open-system-view")
    refute has_element?(view, "#system-views-menu")
    assert has_element?(view, shared("hotel1"))
  end

  test "each distributed system has a part", ctx do
    start(ctx.a, Map.merge(part(:hotel1, :current), part(:hotel2, :current)))
    start(ctx.b, Map.merge(part(:hotel1, :voltage), part(:hotel2, :voltage)))
    assembled(2)
    view = open(ctx)
    for root <- ~w(hotel1 hotel2), do: assert(has_element?(view, shared(root)))
  end

  test "several own systems share a menu, without the parts of others", ctx do
    own = Map.put(@own, :own2, %{system: "PowerSupply:0", modules: %{current: "dev"}})
    start(ctx.a, Map.merge(own, part(:hotel1, :current)))
    start(ctx.b, part(:hotel1, :voltage))
    assembled(1)
    view = open(ctx)

    for name <- ~w(own1 own2),
        do: assert(has_element?(view, "#system-views-menu a#open-system-view-#{name}"))

    refute has_element?(view, "#open-system-view-hotel1")
    assert has_element?(view, shared("hotel1"))
  end

  test "a distributed system without a view has no part", ctx do
    Application.put_env(:secant_service, :systems, [])
    start(ctx.a, part(:hotel1, :current))
    start(ctx.b, part(:hotel1, :voltage))
    assembled(1)
    refute has_element?(open(ctx), "[data-distributed]")
  end

  test "a system moves to a part of its own when another node joins, until forgotten", ctx do
    start(ctx.a, Map.merge(@own, part(:hotel1, :current)))
    view = open(ctx)

    # two systems of the node, as before
    assert has_element?(view, "#system-views-menu a#open-system-view-hotel1")
    refute has_element?(view, "[data-distributed]")

    start(ctx.b, part(:hotel1, :voltage))
    eventually(fn -> has_element?(view, shared("hotel1")) end)
    refute has_element?(view, "#system-views-menu")
    assert has_element?(view, "#open-system-view")

    # B returns without its part: the system is distributed all the same
    change_description(ctx.b, description(ctx.b, @own, @modules))

    eventually(fn ->
      hotel1 = Enum.find(DistributedSystems.list(), &(&1.root == "hotel1"))
      {length(hotel1.contributors), hotel1.missing} == {1, []}
    end)

    assert has_element?(view, shared("hotel1"))

    assert DistributedSystems.forget("hotel1") == :ok
    eventually(fn -> not has_element?(view, "[data-distributed]") end)
    assert has_element?(view, "#system-views-menu a#open-system-view-hotel1")
  end
end
