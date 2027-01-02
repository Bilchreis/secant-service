defmodule SecantServiceWeb.DistributedSystemsLiveTest do
  @moduledoc """
  A system spread over two nodes (draft RFC-110): listed once on the Systems
  page and in the tabs, shown live with the values of both nodes, written to
  on the right one, how it follows its nodes leaving and returning, and how it
  is locked while they are in conflict.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantService.NodeManager
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemNav.Cache
  alias SecantServiceWeb.SystemsLive.Show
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
    for key <- [:systems, :node_operation_starter] do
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

  # `view` is an open page with plots. Those still loading would be cancelled in
  # the middle of a query, which takes the connection all share in a test.
  defp stop(node_id, view \\ nil) do
    if view, do: render_async(view, 2_000)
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

  # the jobs of node operations wait, and come as `{:job, pid}`, for `run/1`
  defp hold_jobs do
    me = self()

    Application.put_env(:secant_service, :node_operation_starter, fn job ->
      task =
        Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
          receive do
            :run -> job.()
          after
            10_000 -> {:error, :expired}
          end
        end)

      send(me, {:job, task.pid})
      task
    end)
  end

  defp run(job) do
    ref = Process.monitor(job)
    send(job, :run)
    assert_receive {:DOWN, ^ref, :process, ^job, :normal}, 5_000
  end

  defp uuid(node_id), do: SecantService.NodeSupervisor.running_uuid(node_id)
  defp session(node_id), do: {node_id, uuid(node_id)}
  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp hex(text), do: Base.encode16(text, case: :lower)
  defp row(address, name), do: "#system-" <> hex(address <> "/" <> name)
  defp tab(address, name), do: "#system-tab-" <> hex(address <> "/" <> name)
  defp name(node_id), do: "eq-sv-#{elem(node_id, 1)}"
  defp contributor(node_id), do: ~s([data-contributor="#{name(node_id)}"])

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

    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet")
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

    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    assert has_element?(view, "#sv-body")
    assert has_element?(view, "#sv-current", "1.0")
    assert has_element?(view, "#sv-voltage", "1.0")
    assert has_element?(view, ~s(#system-connection[data-connected="true"]))
    # once it is remembered
    eventually(fn ->
      has_element?(view, ~s(#open-history[href="/distributed/HZB_magnet.X/history"]))
    end)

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
    send(view.pid, {:plot_data, session(ctx.a), [{"dev", "value", [[2.0, %{t: @t}]]}]})
    send(view.pid, {:recording, session(ctx.a), {:stopped, 1_700_000_200_000, nil}})
    assert render(view) =~ "sv-body"
  end

  test "a write goes to the node of the role, and only while that one is connected", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    {me, a} = {self(), ctx.a}

    # the task runs here: it must ask for the session of node A
    Application.put_env(:secant_service, :node_operation_starter, fn job ->
      send(me, :job)
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, job)
    end)

    render_submit(view, "sv_write", write(a))
    assert_receive :job
    assert_receive {:fake_request, ^a, {:change, "dev", "target", "3.5"}}, 2_000

    # node A disconnects: B keeps the view partly connected
    disconnect(a, @systems_a, %{"dev" => ~w(value status target)}, :disconnected)
    eventually(fn -> has_element?(view, "#system-connection", "Partly connected") end)
    assert has_element?(view, contributor(a) <> "[data-connected=false]")
    assert has_element?(view, "#sv-current [data-offline]", "1.0")
    refute has_element?(view, "#sv-voltage [data-offline]")
    render_submit(view, "sv_write", write(a))
    refute_receive :job, 100
  end

  test "what was typed for a node is not sent to the one that took its place", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    me = self()

    Application.put_env(:secant_service, :node_operation_starter, fn job ->
      send(me, :job)
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, job)
    end)

    type_setpoint(view, ctx.a)

    [form] =
      view |> render() |> LazyHTML.from_document() |> ids("#sv-body form[phx-submit=sv_write]")

    old = write(ctx.a)

    c = unique_node_id()
    stop(ctx.a, view)
    # it was replaced
    assert :ok = DistributedSystems.forget_node("HZB_magnet", name(ctx.a))
    start(c, @systems_a, %{"dev" => ~w(value status target)})
    eventually(fn -> has_element?(view, "#sv-body") and has_element?(view, contributor(c)) end)

    # another field, and empty: a browser keeps the text of one it knows
    refute has_element?(view, "#" <> form)
    refute has_element?(view, "#sv-body input[name=value][value='3.25']")

    render_submit(view, "sv_write", old)
    render_submit(view, "sv_write", Map.delete(old, "session"))
    refute_receive :job, 100

    render_submit(view, "sv_write", write(c))
    assert_receive :job
    assert_receive {:fake_request, ^c, {:change, "dev", "target", "3.5"}}, 2_000
  end

  test "a write still waiting is not sent once its node is no longer part of the system", ctx do
    [first, second] = Enum.sort_by([ctx.a, unique_node_id()], &topic/1)
    dev = %{"dev" => ~w(value status target)}
    shared = &%{description(&1, @systems_a, dev) | equipment_id: "shared"}

    connect_node(second, shared.(second), notify: self())
    assert_receive {:node_services_ready, ^second, _}, 5_000
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")

    hold_jobs()
    render_submit(view, "sv_write", write(second))
    assert_receive {:job, job}

    # the same node at an address that counts first; the other stays connected
    connect_node(first, shared.(first), notify: self())
    eventually(fn -> has_element?(view, contributor_at(first)) end)
    run(job)
    render(view)
    refute_received {:fake_request, _, {:change, _, _, _}}
  end

  test "a write does not go to a session that began while the page took its time", ctx do
    start_a(ctx)
    raw = description(ctx.a, @systems_a, %{"dev" => ~w(value status target)})
    old = uuid(ctx.a)
    [page, ref] = [self(), make_ref()]
    module = %{name: "dev"}
    target = %{name: "target"}

    for job <- [
          &Show.write(page, ref, ctx.a, &1, module, target, fn _read -> {:ok, 3.5} end),
          &Show.run_command(page, ref, ctx.a, &1, module, "go", nil)
        ] do
      now = uuid(ctx.a)
      task = Task.async(fn -> job.(now) end)
      assert_receive {:sv_may_send, ^ref, from}
      # the client is on the new session before the services are
      state = node_state(ctx.a, raw)
      SecantService.FakeNodeStatem.put_state(ctx.a, state)
      send(from, {:sv_may_send, ref, true})
      assert Task.await(task) == {:error, :not_connected}
      SecantService.FakeNodeStatem.put_state(ctx.a, %{state | uuid: old})
    end

    refute_received {:fake_request, _, _}
  end

  test "a slow node does not hold up the page, and its values come once it answers", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    [{slow, _}] = Registry.lookup(Registry.NodeValues, ctx.b)
    :sys.suspend(slow)

    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    assert has_element?(view, "#sv-current", "1.0")
    refute has_element?(view, "#sv-voltage", "1.0")

    :sys.resume(slow)
    eventually(fn -> has_element?(view, "#sv-voltage", "1.0") end, 5_000)
  end

  test "the values of a node that is always slow come, but not over newer ones", ctx do
    b = ctx.b
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.processed_values(b))
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    # what it publishes at its start would be one more message below
    assert_receive {:value_updates, {^b, _}, _}, 1_000
    [{slow, _}] = Registry.lookup(Registry.NodeValues, ctx.b)
    reading = %{data_report: [7.5, %{t: @t}], datainfo: %{"type" => "double"}}

    for {came, shown} <- [{%{}, "1.0"}, {%{{"dev", "value"} => reading}, "7.5"}] do
      :sys.suspend(slow)
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      # asked by the first render, by the page, and in the background
      eventually(fn -> Process.info(slow, :message_queue_len) == {:message_queue_len, 3} end)
      send(view.pid, {:value_updates, session(ctx.b), came})
      _ = :sys.get_state(view.pid)

      # answers these three and nothing after
      :sys.resume(slow)
      :sys.suspend(slow)
      eventually(fn -> assigns(view).slow == %{} end)
      assert has_element?(view, "#sv-voltage", shown)
      :sys.resume(slow)
    end
  end

  test "a node that left is not asked for its values, and the open system keeps its tab", ctx do
    # without A's current no view of the magnet is left
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    [{slow, _}] = Registry.lookup(Registry.NodeValues, ctx.a)
    :sys.suspend(slow)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    assert map_size(assigns(view).slow) == 1
    :sys.resume(slow)

    # a plot of A's, and one of B's
    a = uuid(ctx.a)
    b = uuid(ctx.b)
    send(view.pid, {:sv_xy_plot, "of-a", %{x: {{a, "dev"}, "value"}, y: {{b, "dev"}, "value"}}})
    send(view.pid, {:sv_xy_plot, "of-b", %{x: {{b, "dev"}, "value"}}})

    stop(ctx.a, view)
    eventually(fn -> has_element?(view, "#system-unavailable") end)
    assert assigns(view).slow == %{}
    assert Map.keys(assigns(view).xy_plots) == ["of-b"]
    # nor does one that registers only now come back
    send(view.pid, {:sv_xy_plot, "of-a", %{x: {{a, "dev"}, "value"}}, a})
    assert Map.keys(assigns(view).xy_plots) == ["of-b"]
    assert assigns(view).xy_acq_plots == %{}

    current = tab("distributed", "HZB_magnet") <> "[aria-current=page]"
    assert has_element?(view, current <> ~s([data-connected="false"]))

    start_a(ctx)
    eventually(fn -> has_element?(view, current <> ~s([data-connected="true"])) end)
  end

  test "readings of the session before are not shown as the new one's", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")

    before = session(ctx.a)

    # all this waits for the page: the new session, then a reading of the old
    :sys.suspend(view.pid)
    raw = description(ctx.a, @systems_a, %{"dev" => ~w(value status target)})
    %{uuid: uuid} = change_description(ctx.a, %{raw | description: "another"})

    eventually(fn ->
      [%{contributors: contributors}] = DistributedSystems.list()
      uuid in Enum.map(contributors, & &1.uuid)
    end)

    late = %{data_report: [999.5, %{t: @t}], datainfo: %{"type" => "double"}}
    send(view.pid, {:value_updates, before, %{{"dev", "value"} => late}})
    :sys.resume(view.pid)

    eventually(fn -> has_element?(view, "[id*='#{uuid}']") end)
    assert has_element?(view, "#sv-current", "1.0")
    refute has_element?(view, "#sv-current", "999.5")
  end

  test "a node that leaves is reported missing, and fits in again when it returns", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet")
    assert has_element?(view, "#sv-body")

    stop(ctx.b, view)
    eventually(fn -> has_element?(view, "[data-missing]") end)
    # still the assembled system, with what is left
    assert has_element?(view, "#sv-body")
    assert has_element?(view, ~s(#system-connection[data-connected="false"]))

    start_b(ctx)
    eventually(fn -> not has_element?(view, "[data-missing]") end)
    assert has_element?(view, ~s(#system-connection[data-connected="true"]))

    # a required role's node leaves: no view until it is back
    stop(ctx.a, view)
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

    listed = assembled(1)
    assert {listed.missing, listed.left} == {[], %{}}
  end

  test "two unrelated complete systems of one name stay two, with the reason", ctx do
    psu = %{psu: %{system: "PowerSupply:0", modules: %{current: "dev"}}}
    dev = %{"dev" => ~w(value status target)}
    for id <- [ctx.a, ctx.b], do: start(id, psu, dev)
    assembled(2)

    {:ok, view, _html} = live(ctx.conn, ~p"/systems")
    reason = view |> element("[data-problems]") |> render()

    for id <- [ctx.a, ctx.b] do
      assert reason =~ "eq-sv-#{elem(id, 1)}"
      assert reason =~ "dev"
      assert has_element?(view, row(topic(id), "psu") <> " [data-view-link]")
    end

    # each keeps its own view, and has a tab with its node
    {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.a)}/psu")
    assert has_element?(view, "#sv-body")
    refute has_element?(view, "#open-assembled")
    assert has_element?(view, tab(topic(ctx.a), "psu") <> "[aria-current=page]")
    eventually(fn -> has_element?(view, tab(topic(ctx.b), "psu")) end)
    refute has_element?(view, tab("distributed", "psu"))
  end

  test "the plots of a node are marked while it is disconnected, and load nothing", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    render_async(view, 2_000)
    dev = %{"dev" => ~w(value status target)}

    plot = "#history-" <> Widgets.plot_id(uuid(ctx.a), "current")
    trend = "#" <> Widgets.sparkline_id(uuid(ctx.a), "current")
    assert has_element?(view, plot)
    refute has_element?(view, "#sv-body [data-offline]")
    flush_push_events(view)

    disconnect(ctx.a, @systems_a, dev, :disconnected)
    eventually(fn -> has_element?(view, plot <> " [data-offline]", "disconnected") end)
    assert has_element?(view, "[title*=disconnected] " <> trend)

    disconnect(ctx.a, @systems_a, dev, :initialized)
    eventually(fn -> not has_element?(view, "#sv-body [data-offline]") end)
    assert has_element?(view, plot)
    # the end of the recording breaks the line, nothing is loaded or replaced
    assert Enum.reject(flush_push_events(view), &String.starts_with?(&1, "gap-chart-")) == []
  end

  test "readings and gaps go to the plots of their node only", ctx do
    start_a(ctx)
    # B's module of the same name also has a plot: it plays `voltage`
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    render_async(view, 2_000)
    id = Widgets.plot_id(uuid(ctx.a), "current")
    t = System.os_time(:microsecond) / 1_000_000
    batch = fn value -> [{"dev", "value", [[value, %{t: t}]]}] end

    send(view.pid, {:plot_data, session(ctx.b), batch.(9.0)})
    send(view.pid, {:recording, session(ctx.b), {:stopped, 1_700_000_200_000, nil}})
    render(view)
    refute_push_event(view, "extend-chart-" <> id, _, 50)
    refute_push_event(view, "gap-chart-" <> id, _, 50)

    send(view.pid, {:plot_data, session(ctx.a), batch.(2.0)})
    send(view.pid, {:recording, session(ctx.a), {:stopped, 1_700_000_200_000, nil}})
    render(view)
    assert_push_event(view, "extend-chart-" <> ^id, _)
    assert_push_event(view, "gap-chart-" <> ^id, _)
  end

  test "a typed setpoint stays while another node joins", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    typed = "#sv-body input[name=value][value='3.25']"
    type_setpoint(view, ctx.a)
    assert has_element?(view, typed)
    assert has_element?(view, "#sv-power [data-part=absent]")

    c = unique_node_id()

    start(
      c,
      %{
        HZB_magnet: %{system: "VectorMagnet:0", modules: %{X: "ax"}},
        ax: %{system: "PowerSupply:0", modules: %{power: "dev"}}
      },
      %{"dev" => ~w(value)}
    )

    eventually(fn -> has_element?(view, "#sv-power", "1.0") end)
    assert has_element?(view, contributor(c))
    assert has_element?(view, typed)
  end

  describe "a node's part" do
    # node A has a second root that binds the same axis
    @with_rack Map.put(@systems_a, :rack, %{system: "VectorMagnet:0", modules: %{X: "axis"}})

    test "leads to the assembled system, as do the subsystems only it contains", ctx do
      start_a(ctx)
      # alone it is a system of its node
      {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.a)}/HZB_magnet")
      assert has_element?(view, "#sv-body")

      start_b(ctx)
      assembled(2)

      for {id, name, path} <- [
            {ctx.a, "HZB_magnet", "HZB_magnet"},
            {ctx.a, "axis", "HZB_magnet.X"},
            {ctx.b, "axis_x", "HZB_magnet.X"}
          ] do
        to = "/distributed/#{path}"

        assert {:error, {:live_redirect, %{to: ^to}}} =
                 live(ctx.conn, ~p"/systems/#{topic(id)}/#{name}")

        # with the page of its view
        to = to <> "?page=x"

        assert {:error, {:live_redirect, %{to: ^to}}} =
                 live(ctx.conn, ~p"/systems/#{topic(id)}/#{name}?page=x")
      end

      # one of its own does not
      assert {:ok, _view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.b)}/solo")
    end

    test "shares a subsystem with a system of the node's own: that opens on the node", ctx do
      start_a(ctx, @with_rack)
      start_b(ctx)
      assembled(2)

      {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.a)}/axis")
      assert has_element?(view, "#sv-system", "axis")
      refute has_element?(view, "#open-assembled")
      # and counts under that system
      assert has_element?(view, tab(topic(ctx.a), "rack") <> "[aria-current=page]")
      assert has_element?(view, tab("distributed", "HZB_magnet"))
      refute has_element?(view, tab(topic(ctx.a), "HZB_magnet"))

      {:ok, view, _html} = live(ctx.conn, ~p"/systems")
      assert has_element?(view, row(topic(ctx.a), "axis"))
    end

    test "that is open when another node joins stays, with a link and its tab", ctx do
      start_a(ctx)
      {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.a)}/axis")
      type_setpoint(view, ctx.a)
      own = tab(topic(ctx.a), "HZB_magnet")
      assert has_element?(view, own <> "[aria-current=page]")

      start_b(ctx)
      eventually(fn -> has_element?(view, "#open-assembled [data-nodes='2']") end)
      assert has_element?(view, "#sv-body input[name=value][value='3.25']")
      assert has_element?(view, own <> "[aria-current=page]")
      assert has_element?(view, tab("distributed", "HZB_magnet"))

      to = "/distributed/HZB_magnet.X"
      view |> element("#open-assembled") |> render_click()
      assert_redirect(view, to)

      # on the assembled page, the part has no tab any more
      {:ok, view, _html} = live(ctx.conn, to)
      refute has_element?(view, own)

      # nor on that of any other system
      {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.b)}/solo")
      refute has_element?(view, own)
    end
  end

  test "the tabs of own and distributed systems are there from the first render", ctx do
    start_a(
      ctx,
      Map.put(@systems_a, :mine, %{system: "PowerSupply:0", modules: %{current: "dev"}})
    )

    start_b(ctx)
    assembled(2)

    tabs = [
      tab("distributed", "HZB_magnet"),
      tab(topic(ctx.a), "mine"),
      tab(topic(ctx.b), "solo")
    ]

    # the tabs of a node are cached once its services are up
    eventually(fn ->
      {cached, _missing} = Cache.snapshot(exclude: nil)
      is_map_key(cached, ctx.a) and is_map_key(cached, ctx.b)
    end)

    for path <- [
          ~p"/distributed/HZB_magnet",
          ~p"/systems/#{topic(ctx.a)}/mine",
          ~p"/systems/#{topic(ctx.b)}/solo"
        ] do
      page = ctx.conn |> get(path) |> html_response(200) |> LazyHTML.from_document()

      for tab <- tabs,
          do: assert(Enum.count(LazyHTML.query(page, tab)) == 1, "#{tab} on #{path}")

      assert Enum.count(LazyHTML.query(page, "#system-tabs [id^=system-tab-]")) == 3
    end
  end

  # a node that restarts on another port keeps its services at the old one
  test "a part is not listed at an address its node has left", ctx do
    {_host, port} = ctx.a
    old = unique_node_id()
    systems = Map.put(@systems_a, :mine, %{system: "PowerSupply:0", modules: %{current: "dev"}})
    modules = %{"dev" => ~w(value status target)}
    raw = %{description(old, systems, modules) | equipment_id: "eq-sv-#{port}"}

    start_a(ctx, systems)
    start_b(ctx)
    connect_node(old, raw, notify: self())
    assert_receive {:node_services_ready, ^old, _}, 5_000

    client = node_state(old, raw, uuid(old))
    broadcast("state_change", {:state_change, topic(old), %{client | state: :disconnected}})
    eventually(fn -> match?([%{stale: [_], contributors: [_, _]}], DistributedSystems.list()) end)

    {:ok, page, _html} = live(ctx.conn, ~p"/systems")
    assert has_element?(page, row("distributed", "HZB_magnet"))
    # what is its own is in the section of its equipment id, with both nodes
    assert has_element?(page, row(topic(ctx.a), "mine"))
    page |> element("[id='systems-node-#{topic(old)}']") |> render_click()
    assert has_element?(page, row(topic(old), "mine"))
    refute has_element?(page, row(topic(old), "HZB_magnet"))

    # and its address leads to the assembled system
    assert {:error, {:live_redirect, %{to: "/distributed/HZB_magnet"}}} =
             live(ctx.conn, ~p"/systems/#{topic(old)}/HZB_magnet")
  end

  test "the tab counts the nodes, and says when not all are connected", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.b)}/solo")
    tab = tab("distributed", "HZB_magnet")
    assert has_element?(view, tab <> "[data-connected=true]", "2 nodes")

    disconnect(ctx.a, @systems_a, %{"dev" => ~w(value status target)}, :disconnected)
    eventually(fn -> has_element?(view, tab <> "[data-connected=false]", "2 nodes") end)
  end

  test "the Systems page names a missing node", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems")
    stop(ctx.b)
    eventually(fn -> has_element?(view, "[data-missing='eq-sv-#{elem(ctx.b, 1)}']") end)
    assert has_element?(view, row("distributed", "HZB_magnet"))
    assert has_element?(view, contributor(ctx.a))
  end

  test "a page without a view says why, and shows the nodes", ctx do
    # no definition for the system
    Application.put_env(:secant_service, :systems, [PowerSupply])
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet")
    assert has_element?(view, "#system-unavailable", "No view for HZB_magnet")
    refute has_element?(view, "[data-lacking]")
    for id <- [ctx.a, ctx.b], do: assert(has_element?(view, contributor(id)))

    stop(ctx.b, view)
    eventually(fn -> has_element?(view, "#system-unavailable [data-missing]") end)

    # one that is on no node, or on one only
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/nope")
    assert has_element?(view, "#system-unavailable")
  end

  test "a page whose parts stop fitting gives the reasons, and opens once they fit", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    assert has_element?(view, "#sv-body")

    modules = %{"dev" => ~w(value), "cur" => ~w(value status target)}
    # what is typed for node A outlasts the time without a view
    {:ok, axis, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    type_setpoint(axis, ctx.a)

    clash = put_in(@systems_b.axis_x.modules, %{current: "dev"})
    change_description(ctx.b, description(ctx.b, clash, modules))
    eventually(fn -> has_element?(view, "#system-unavailable [data-problems]", "current") end)
    for id <- [ctx.a, ctx.b], do: assert(has_element?(view, contributor(id)))
    eventually(fn -> has_element?(axis, "#system-unavailable") end)

    change_description(ctx.b, description(ctx.b, @systems_b, modules))
    eventually(fn -> has_element?(view, "#sv-voltage", "1.0") end)
    eventually(fn -> has_element?(axis, "#sv-body input[name=value][value='3.25']") end)
  end

  describe "a conflict" do
    # a node with a role of node A's
    defp start_rival(systems \\ @systems_a) do
      c = unique_node_id()
      start(c, systems, %{"dev" => ~w(value status target)})
      c
    end

    defp locked?(view), do: has_element?(view, "[data-conflict=HZB_magnet]")

    setup ctx do
      start_a(ctx)
      start_b(ctx)
      assembled(2)
      hold_jobs()
      :ok
    end

    test "locks the open view, with the reason, until it is over", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      type_setpoint(view, ctx.a)
      refute locked?(view)

      c = start_rival()
      eventually(fn -> locked?(view) end)
      warning = "#system-header [data-conflict]"
      assert has_element?(view, warning <> " [data-problems]", "HZB_magnet.X.current")
      assert has_element?(view, warning <> " [data-outsiders]", name(c))
      # still with the values of the nodes that belong to it
      assert has_element?(view, "#sv-current", "1.0")
      refute has_element?(view, contributor(c))
      assert has_element?(view, "#sv-body input[name=value][disabled][title*=conflict]")

      render_submit(view, "sv_write", write(ctx.a))
      refute_received {:job, _}
      assert has_element?(view, "#sv-body .sv-feedback", "conflict")

      stop(c, view)
      eventually(fn -> not locked?(view) end)
      assert has_element?(view, "#sv-body input[name=value]:not([disabled])")
      render_submit(view, "sv_write", write(ctx.a))
      assert_received {:job, _}
    end

    test "lets stop through", ctx do
      raw =
        ctx.a
        |> description(@systems_a, %{"dev" => ~w(value status target)})
        |> put_accessible("dev", :stop, %{datainfo: %{type: "command"}, description: "stop"})

      %{uuid: uuid} = change_description(ctx.a, raw)
      eventually(fn -> uuid in Enum.map(assembled(2).contributors, & &1.uuid) end)
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      start_rival()
      eventually(fn -> locked?(view) end)
      stop = "#sv-body form:has(input[value=stop])"
      assert has_element?(view, stop <> " button:not([disabled])")
      view |> element(stop) |> render_submit()
      assert_received {:job, job}
      run(job)
      a = ctx.a
      assert_receive {:fake_request, ^a, {:do, "dev", "stop", "null"}}, 2_000
    end

    test "keeps what was typed", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      type_setpoint(view, ctx.a)
      c = start_rival()
      eventually(fn -> locked?(view) end)
      stop(c, view)
      eventually(fn -> not locked?(view) end)
      assert has_element?(view, "#sv-body input[name=value][value='3.25']:not([disabled])")
    end

    test "stops a write that was entered before and not sent yet", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      render_submit(view, "sv_write", write(ctx.a))
      assert_received {:job, job}
      start_rival()
      eventually(fn -> locked?(view) end)
      run(job)
      eventually(fn -> has_element?(view, "#sv-body .sv-feedback", "conflict") end)
      refute_received {:fake_request, _, {:change, _, _, _}}
    end

    test "locks the parts of all nodes, but no other system of theirs", ctx do
      c = start_rival()
      eventually(fn -> hd(DistributedSystems.list()).conflict end)

      {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(c)}/axis")
      assert locked?(view)
      render_submit(view, "sv_write", write(c))
      refute_received {:job, _}

      {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{topic(ctx.b)}/solo")
      refute locked?(view)
      render_submit(view, "sv_write", write(ctx.b))
      assert_received {:job, _}
    end

    test "is shown on the Systems page, and ends when the replaced node is forgotten", ctx do
      stop(ctx.a)
      c = start_rival()
      {:ok, view, _html} = live(ctx.conn, ~p"/systems")
      eventually(fn -> locked?(view) end)

      {:ok, page, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet")
      assert has_element?(page, "#system-unavailable [data-conflict]", name(ctx.a))
      page |> element("[data-conflict] [data-forget='#{name(ctx.a)}']") |> render_click()
      eventually(fn -> has_element?(page, "#sv-body") and not locked?(page) end)
      assert has_element?(page, contributor(c))
      eventually(fn -> not locked?(view) end)
    end
  end

  test "a system whose own nodes are gone is listed while another node claims a role", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems")
    section = "#systems-distributed-" <> hex("HZB_magnet")
    eventually(fn -> has_element?(view, section) end)

    disconnect(ctx.a, @systems_a, %{"dev" => ~w(value status target)}, :disconnected)
    eventually(fn -> has_element?(view, section <> " [data-connected=false]") end)

    stop(ctx.a)
    stop(ctx.b)
    eventually(fn -> not has_element?(view, section) end)

    start(unique_node_id(), @systems_a, %{"dev" => ~w(value status target)})
    eventually(fn -> has_element?(view, section <> " [data-conflict]") end)
  end

  describe "forgetting" do
    setup ctx do
      start_a(ctx)
      start_b(ctx)
      assembled(2)
      :ok
    end

    test "a missing node takes it off every page, and its roles are not missing", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      {:ok, list, _html} = live(ctx.conn, ~p"/systems")
      refute has_element?(view, "[data-forget], [data-forget-system]")

      stop(ctx.b, view)
      eventually(fn -> has_element?(view, "[data-missing] time") end)
      # it still belongs to the system
      assert has_element?(view, "#subsystem-menu [data-nodes='2']")
      eventually(fn -> has_element?(view, "#sv-voltage [data-part=missing]") end)
      list |> element("[data-forget='#{name(ctx.b)}']") |> render_click()

      for page <- [view, list],
          do: eventually(fn -> not has_element?(page, "[data-missing]") end)

      assert has_element?(view, "#sv-body")
      refute has_element?(view, "#sv-voltage [data-part=missing]")
    end

    test "is refused for a node that is back meanwhile, with the reason", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
      render_click(view, "forget_node", %{"root" => "HZB_magnet", "name" => name(ctx.b)})
      eventually(fn -> has_element?(view, "#flash-error", "it is connected") end)
      assert length(hd(DistributedSystems.list()).contributors) == 2
    end

    test "a system that is off takes it off the list of recorded ones", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet")
      {:ok, index, _html} = live(ctx.conn, ~p"/systems")
      {:ok, list, _html} = live(ctx.conn, ~p"/browse/systems")
      recorded = "#recorded-systems [data-system=HZB_magnet]"
      eventually(fn -> has_element?(list, recorded <> " [data-connected=true]") end)
      # not while both of its nodes are there
      refute has_element?(list, "[data-forget-system]")
      stop(ctx.a, view)
      stop(ctx.b, view)
      eventually(fn -> has_element?(view, "#system-unavailable", "No node of HZB_magnet") end)
      for id <- [ctx.a, ctx.b], do: assert(has_element?(view, "[data-missing='#{name(id)}']"))
      # only listed with the recordings then
      eventually(fn -> not has_element?(index, "[id^=systems-distributed-]") end)
      assert has_element?(index, "#systems-to-recordings[href='/browse/systems']")
      eventually(fn -> has_element?(list, recorded <> " [data-missing='#{name(ctx.a)}']") end)

      # it opens by itself
      start_a(ctx)
      eventually(fn -> has_element?(view, "#sv-body") end)
      stop(ctx.a, view)
      eventually(fn -> has_element?(list, "[data-forget-system]") end)

      # its sessions are then listed with their nodes
      list |> element("[data-forget-system]") |> render_click()
      eventually(fn -> not has_element?(list, "[data-forget-system]") end)

      for id <- [ctx.a, ctx.b] do
        open = "/browse/systems?system=HZB_magnet&node=#{name(id)}"
        eventually(fn -> has_element?(list, recorded <> ~s( a[href="#{open}"])) end)
      end

      eventually(fn -> has_element?(view, "#system-unavailable", "There is no") end)
    end
  end

  test "the address of the node page leads to no distributed system", ctx do
    start_a(ctx)
    start_b(ctx)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, "/systems/distributed/HZB_magnet")
    assert has_element?(view, "#system-unavailable", "Node not connected")
  end

  defp ids(html, selector),
    do: html |> LazyHTML.query(selector) |> LazyHTML.attribute("id")

  defp contributor_at(node_id), do: "a[data-contributor][title^='#{topic(node_id)}']"

  # what the field of the setpoint sends while `node_id` provides it
  defp write(node_id) do
    %{
      "role" => "current",
      "session" => uuid(node_id),
      "param" => "target",
      "path" => "",
      "value" => "3.5"
    }
  end

  defp type_setpoint(view, node_id) do
    render_change(view, "sv_validate", %{
      "role" => "current",
      "session" => uuid(node_id),
      "param" => "target",
      "path" => "",
      "value" => "3.25"
    })
  end

  # the events pushed to the page so far, which a test process gets as messages
  defp flush_push_events(%{proxy: {ref, _topic, _pid}} = view) do
    render(view)

    Stream.repeatedly(fn ->
      receive do
        {^ref, {:push_event, name, _payload}} -> name
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(& &1)
  end

  test "its history is linked while it is remembered, and leads back while a node is there",
       ctx do
    start_a(ctx)
    {:ok, index, _html} = live(ctx.conn, ~p"/systems")
    link = ~s([data-history="HZB_magnet"][href="/distributed/HZB_magnet/history"])
    # one node alone is no distributed system
    refute has_element?(index, link)

    start_b(ctx)
    eventually(fn -> has_element?(index, link) end)

    eventually(fn ->
      match?({:ok, [_, _ | _], _nodes}, SecantService.DistributedSystems.recordings("HZB_magnet"))
    end)

    {:ok, history, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X/history")
    assert has_element?(history, ~s(#open-live[href="/distributed/HZB_magnet.X"]))

    stop(ctx.a)
    stop(ctx.b)
    eventually(fn -> not has_element?(index, link) end)
    eventually(fn -> not has_element?(history, "#open-live") end)

    {:ok, view, _html} = live(ctx.conn, ~p"/distributed/HZB_magnet.X")
    assert has_element?(view, "#system-unavailable")
    assert has_element?(view, ~s(#open-history[href="/distributed/HZB_magnet.X/history"]))
  end
end
