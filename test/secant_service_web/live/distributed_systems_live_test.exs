defmodule SecantServiceWeb.DistributedSystemsLiveTest do
  @moduledoc """
  A system spread over two nodes (draft RFC-110): listed once on the Systems
  page and in the tabs, shown live with the values of both nodes, written to
  on the right one, and how it follows its nodes leaving and returning.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantService.NodeManager
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet}

  @t 1_700_000_100.0

  # the magnet's axis X: its current on node A, its voltage on node B, both
  # by a module `dev`; B also has a system of its own
  @systems_a %{
    HZB_magnet: %{system: "VectorMagnet:0", description: "magnet", modules: %{X: "axis"}},
    axis: %{system: "PowerSupply:0", modules: %{current: "dev"}}
  }
  @systems_b %{
    HZB_magnet: %{system: "VectorMagnet:0", modules: %{X: "axis_x"}},
    axis_x: %{system: "PowerSupply:0", modules: %{voltage: "dev"}},
    solo: %{system: "PowerSupply:0", modules: %{current: "cur"}}
  }

  setup do
    for key <- [:systems, :system_view_task_starter] do
      previous = Application.fetch_env(:secant_service, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:secant_service, key, value)
          :error -> Application.delete_env(:secant_service, key)
        end
      end)
    end

    Application.put_env(:secant_service, :systems, [PowerSupply, VectorMagnet])
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())

    # it remembers which nodes were part of a system
    :ok = Supervisor.terminate_child(SecantService.Supervisor, DistributedSystems)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, DistributedSystems)
    {:ok, a: unique_node_id(), b: unique_node_id()}
  end

  defp start(node_id, systems, modules) do
    connect_node(node_id, description(node_id, systems, modules), notify: self())
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  defp start_a(ctx, systems \\ @systems_a),
    do: start(ctx.a, systems, %{"dev" => ~w(value status target)})

  defp start_b(ctx, systems \\ @systems_b),
    do: start(ctx.b, systems, %{"dev" => ~w(value), "cur" => ~w(value status target)})

  defp stop(node_id) do
    remove_node(node_id)
    assert :ok = NodeManager.sync_nodes!()
    assert_receive {:node_services_stopped, ^node_id}, 5_000
  end

  defp assembled(count) do
    eventually(fn ->
      Enum.find(DistributedSystems.list(), &(length(&1.contributors) == count))
    end)
  end

  defp disconnect(node_id, systems, modules, state) do
    client = node_state(node_id, description(node_id, systems, modules), uuid(node_id))
    broadcast("state_change", {:state_change, topic(node_id), %{client | state: state}})
  end

  defp uuid(node_id), do: SecantService.NodeSupervisor.running_uuid(node_id)
  defp hex(text), do: Base.encode16(text, case: :lower)
  defp row(address, name), do: "#system-" <> hex(address <> "/" <> name)
  defp tab(address, name), do: "#system-tab-" <> hex(address <> "/" <> name)
  defp contributor(node_id), do: ~s([data-contributor="eq-sv-#{elem(node_id, 1)}"])

  test "the Systems page lists it once, assembled, and other systems with their node", ctx do
    start_a(ctx)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems")
    # one node alone: a system of that node
    assert has_element?(view, row(topic(ctx.a), "HZB_magnet"))

    start_b(ctx)
    eventually(fn -> has_element?(view, row("distributed", "HZB_magnet")) end)

    assert has_element?(view, contributor(ctx.a))
    assert has_element?(view, contributor(ctx.b))
    assert has_element?(view, row("distributed", "HZB_magnet.X") <> " [data-view-link]")
    refute has_element?(view, row(topic(ctx.a), "HZB_magnet"))
    refute has_element?(view, row(topic(ctx.b), "axis_x"))
    assert has_element?(view, row(topic(ctx.b), "solo"))
  end

  test "parts that do not fit together stay with their nodes, with the reason", ctx do
    start_a(ctx)
    start_b(ctx, put_in(@systems_b.axis_x.modules, %{current: "dev"}))
    assembled(2)

    {:ok, view, _html} = live(ctx.conn, ~p"/systems")
    assert has_element?(view, "[data-problems]", "HZB_magnet.X.current is provided by")
    refute has_element?(view, row("distributed", "HZB_magnet"))
    assert has_element?(view, row(topic(ctx.a), "HZB_magnet"))
    assert has_element?(view, row(topic(ctx.b), "HZB_magnet"))

    {:ok, view, _html} = live(ctx.conn, ~p"/systems/distributed/HZB_magnet")
    assert has_element?(view, "#system-unavailable [data-problems]")
  end

  test "roots that differ only in case are reported", ctx do
    start_a(ctx)
    {root, rest} = Map.pop(@systems_b, :HZB_magnet)
    start_b(ctx, Map.put(rest, :hzb_magnet, root))

    eventually(fn -> length(DistributedSystems.list()) == 2 end)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems")
    assert has_element?(view, "[data-problems]", "differ only in letter case")
    assert has_element?(view, row(topic(ctx.a), "HZB_magnet"))
  end

  test "the live view follows both nodes, also where their modules share a name", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)

    {:ok, view, _html} = live(ctx.conn, ~p"/systems/distributed/HZB_magnet.X")
    assert has_element?(view, "#sv-body")
    assert has_element?(view, "#sv-current", "1.0")
    assert has_element?(view, "#sv-voltage", "1.0")
    assert has_element?(view, ~s(#system-connection[data-connected="true"]))
    refute has_element?(view, "#open-history")

    send_value_update(ctx.a, "dev", "value", [42.5, %{t: @t}])
    eventually(fn -> has_element?(view, "#sv-current", "42.5") end)
    assert has_element?(view, "#sv-voltage", "1.0")

    send_value_update(ctx.b, "dev", "value", [7.25, %{t: @t}])
    eventually(fn -> has_element?(view, "#sv-voltage", "7.25") end)
    assert has_element?(view, "#sv-current", "42.5")

    # one tab for the assembled system, none for its parts
    assert has_element?(view, tab("distributed", "HZB_magnet") <> "[aria-current=page]")
    refute has_element?(view, tab(topic(ctx.a), "HZB_magnet"))
    refute has_element?(view, tab(topic(ctx.b), "HZB_magnet"))
    eventually(fn -> has_element?(view, tab(topic(ctx.b), "solo")) end)

    # the plot of a role carries the session of its node, and takes its data
    assert has_element?(view, ~s([id*="#{Widgets.plot_id(uuid(ctx.a), "current")}"]))
    send(view.pid, {:node_plots, ctx.a, {:plot_data, [{"dev", "value", [[2.0, %{t: @t}]]}]}})
    send(view.pid, {:node_plots, ctx.a, {:recording, :stopped, 1_700_000_200_000, nil}})
    assert render(view) =~ "sv-body"
  end

  test "a write goes to the node of the role, and only while that one is connected", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems/distributed/HZB_magnet.X")
    {me, a} = {self(), ctx.a}

    # the task runs here: it must ask for the session of node A
    Application.put_env(:secant_service, :system_view_task_starter, fn job ->
      send(me, :job)
      Task.Supervisor.start_child(SecantService.TaskSupervisor, job)
    end)

    write = %{"role" => "current", "param" => "target", "path" => "", "value" => "3.5"}
    render_submit(view, "sv_write", write)
    assert_receive :job
    assert_receive {:fake_request, ^a, {:change, "dev", "target", "3.5"}}, 2_000

    # node A disconnects: B keeps the view partly connected
    disconnect(a, @systems_a, %{"dev" => ~w(value status target)}, :disconnected)
    eventually(fn -> has_element?(view, "#system-connection", "partly connected") end)
    assert has_element?(view, contributor(a) <> "[data-connected=false]")
    assert has_element?(view, "#sv-current [data-offline]", "1.0")
    refute has_element?(view, "#sv-voltage [data-offline]")
    render_submit(view, "sv_write", write)
    refute_receive :job, 100
  end

  test "a node that leaves is reported missing, and fits in again when it returns", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems/distributed/HZB_magnet")
    assert has_element?(view, "#sv-body")

    stop(ctx.b)
    eventually(fn -> has_element?(view, "[data-missing]") end)
    # still the assembled system, with what is left
    assert has_element?(view, "#sv-body")
    assert has_element?(view, ~s(#system-connection[data-connected="false"]))

    start_b(ctx)
    eventually(fn -> not has_element?(view, "[data-missing]") end)
    assert has_element?(view, ~s(#system-connection[data-connected="true"]))

    # a required role's node leaves: no view until it is back
    stop(ctx.a)
    eventually(fn -> has_element?(view, "#system-unavailable") end)
    start_a(ctx)
    eventually(fn -> has_element?(view, "#sv-body") end)
  end

  test "a node that returns without the system is no longer part of it", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)

    change_description(
      ctx.b,
      description(ctx.b, Map.take(@systems_b, [:solo]), %{"cur" => ~w(value status target)})
    )

    eventually(fn -> DistributedSystems.list() == [] end)
  end
end
