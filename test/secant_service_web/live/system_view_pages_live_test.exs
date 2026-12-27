defmodule SecantServiceWeb.SystemViewPagesLiveTest do
  @moduledoc """
  The live view of a system whose view has pages: tabs, switching, the page in
  the address, faults, and parts that come and go.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantServiceWeb.TestSystems.{PowerSupply, PowerSupplyPages}

  @t 1_700_000_100.0

  setup %{conn: conn} do
    previous = Application.fetch_env(:secant_service, :systems)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Application.put_env(:secant_service, :systems, [PowerSupplyPages])
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()
    {:ok, conn: conn, node_id: node_id, path: ~p"/systems/#{topic(node_id)}/mag5t_x"}
  end

  defp start(node_id, raw \\ nil) do
    connect_node(node_id, raw || description(node_id))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  defp open(ctx, query \\ "") do
    {:ok, view, _html} = live(ctx.conn, ctx.path <> query)
    render_async(view, 2_000)
    view
  end

  # a description whose power supply has other roles than the current
  defp with_roles(node_id, roles) do
    supply = %{system: "PowerSupply:0", modules: Map.put(roles, :current, "magcur_x")}
    description(node_id, %{mag5t_x: supply})
  end

  defp shown?(view, key) do
    has_element?(view, "#view-page-#{key}:not([hidden])") and
      has_element?(view, "#view-tab-#{key}[aria-current=page]") and
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".sv-view-page:not([hidden])")
      |> Enum.count() == 1
  end

  test "opens on the first page, with a tab for each", ctx do
    start(ctx.node_id)
    view = open(ctx)

    assert shown?(view, "overview")

    assert has_element?(
             view,
             "#system-header #view-tabs[aria-label] #view-tab-current",
             "Current"
           )

    assert has_element?(view, "#view-page-current[hidden] #page-current")
    # an address without a page is the first one's
    assert has_element?(view, ~s(#view-tab-overview[href="#{ctx.path}"]))
    assert has_element?(view, ~s(#view-tab-voltage[href="#{ctx.path}?page=voltage"]))
  end

  test "a view with a body has no tabs", ctx do
    Application.put_env(:secant_service, :systems, [PowerSupply])
    start(ctx.node_id)
    view = open(ctx, "?page=current")
    assert has_element?(view, "#view-page-only:not([hidden]):not(.sv-view-page) #sv-body")
    # it is fitted to the window as a page is
    assert has_element?(view, "#view-page-only[phx-hook=FitPage] > .sv-page-content #sv-body")
    refute has_element?(view, "#view-tabs")
  end

  test "switching keeps the page's state, and is in the address", ctx do
    start(ctx.node_id)
    view = open(ctx)
    view |> element("#view-tab-current") |> render_click()
    assert_patch(view, ctx.path <> "?page=current")
    assert shown?(view, "current")
    view |> element("#page-counter") |> render_click()

    view |> element("#view-tab-overview") |> render_click()
    assert_patch(view, ctx.path)
    assert shown?(view, "overview")
    send_value_update(ctx.node_id, "magcur_x", "value", [42.5, %{t: @t}])
    eventually(fn -> has_element?(view, "#sv-body", "42.5") end)

    view |> element("#view-tab-current") |> render_click()
    assert has_element?(view, "#page-counter", "1")
  end

  test "opens on the page of the address, and keeps it in its links and over a load", ctx do
    start(ctx.node_id)
    view = open(ctx, "?page=current")
    assert shown?(view, "current")
    assert view |> element("#open-history") |> render() =~ "/systems/mag5t_x?page=current"

    send(view.pid, {:system_definitions, 1})
    {to, _flash} = assert_redirect(view, 2_000)
    assert to == ctx.path <> "?page=current"
  end

  test "an unknown page shows the first", ctx do
    start(ctx.node_id)
    assert ctx |> open("?page=nope") |> shown?("overview")
    assert ctx |> open("?page[]=current") |> shown?("overview")
  end

  test "opened while the node starts, shows the page of the address once it is there", ctx do
    raw = description(ctx.node_id)
    seed_node_table(ctx.node_id, raw)
    start_supervised!({FakeNodeStatem, {ctx.node_id, node_state(ctx.node_id, raw), []}})
    {:ok, view, _html} = live(ctx.conn, ctx.path <> "?page=current")
    assert has_element?(view, "#system-unavailable")

    broadcast("new_node", {:new_node, topic(ctx.node_id), node_state(ctx.node_id, raw)})
    eventually(fn -> has_element?(view, "#view-page-current:not([hidden])") end)
  end

  test "a fault marks the tab of its page, until it is over", ctx do
    start(ctx.node_id)
    view = open(ctx)
    refute has_element?(view, "[data-fault]")

    for {code, state} <- [{400, "error"}, {200, "warning"}] do
      send_value_update(ctx.node_id, "magcur_x", "status", [[code, "ouch"], %{t: @t + code}])
      eventually(fn -> has_element?(view, "#view-tab-current [data-fault=#{state}]") end)
      assert has_element?(view, "#view-tab-current[title$='current']", state)
      refute has_element?(view, "#view-tab-overview [data-fault]")
    end

    send_value_update(ctx.node_id, "magcur_x", "status", [[100, "fine"], %{t: @t + 500}])
    eventually(fn -> not has_element?(view, "[data-fault]") end)
  end

  test "the tab of an optional part comes and goes with it, one of a missing part stays", ctx do
    %{node_id: node_id} = ctx
    start(node_id, with_roles(node_id, %{}))
    view = open(ctx, "?page=voltage")
    refute has_element?(view, "#view-tab-voltage")
    refute has_element?(view, "#view-page-voltage")
    assert shown?(view, "overview")
    assert has_element?(view, "#view-tab-power")
    assert has_element?(view, "#view-page-power [data-page-missing]")
    # the first page names the part too, and shows its drawing without it
    refute has_element?(view, "#view-page-overview [data-page-missing]")

    change_description(node_id, with_roles(node_id, %{voltage: "magvolt_x", power: "magcur_old"}))
    eventually(fn -> has_element?(view, "#view-page-voltage:not([hidden])") end)
    refute has_element?(view, "[data-page-missing]")
    assert has_element?(view, "#page-power")
  end

  test "an address of another system, as the browser's back button brings it, opens anew", ctx do
    start(ctx.node_id)

    for to <- [
          ~p"/systems/#{topic(ctx.node_id)}/mag5t?page=x",
          ~p"/systems/#{"127.0.0.1:1"}/mag5t_x",
          "/distributed/mag5t_x?page=current"
        ] do
      view = open(ctx)
      assert {:error, {:live_redirect, %{to: ^to}}} = render_patch(view, to)
    end

    # a query names no system
    view = open(ctx, "?path=other")
    render_patch(view, ctx.path <> "?path=other&page=current")
    assert shown?(view, "current")
  end
end
