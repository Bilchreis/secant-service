defmodule SecantServiceWeb.SystemViewLiveTest do
  @moduledoc """
  The live view of a SECoP system: opening it, its live values, following
  the node and definition loads, its plots, a failing body, and its writes
  and commands.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures

  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.PowerSupply

  @t 1_700_000_100.0

  setup %{conn: conn} do
    for key <- [
          :systems,
          :system_view_task_starter,
          :system_view_reader,
          :system_view_write_timeout_ms
        ] do
      previous = Application.fetch_env(:secant_service, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:secant_service, key, value)
          :error -> Application.delete_env(:secant_service, key)
        end
      end)
    end

    Application.put_env(:secant_service, :systems, [PowerSupply])
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()
    {:ok, conn: conn, node_id: node_id, path: ~p"/systems/#{topic(node_id)}/mag5t_x"}
  end

  defp open(ctx, raw \\ nil) do
    node_id = ctx.node_id
    connect_node(node_id, raw || description(node_id))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    {:ok, view, _html} = live(ctx.conn, ctx.path)
    render_async(view, 2_000)
    view
  end

  defp uuid(node_id) do
    {:ok, {node, _values}} = SecantService.NodeValues.get_snapshot(node_id)
    node.uuid
  end

  defp session(ctx), do: {ctx.node_id, uuid(ctx.node_id)}

  describe "opening" do
    test "shows the view's body with current values, history link, and live updates", ctx do
      view = open(ctx)

      assert has_element?(view, "#sv-body #sv-system", "mag5t_x")
      assert has_element?(view, "#sv-current", "1.0")
      assert has_element?(view, "#sv-voltage", "1.0")
      # optional role `power` is not mapped: missing, and its part left out
      assert has_element?(view, ~s(#sv-power [data-part="absent"]))
      assert has_element?(view, "#sv-voltage-part")
      refute has_element?(view, "#sv-power-part")
      assert has_element?(view, ~s(#system-connection[data-connected="true"]))
      # which node it is, whatever is switched on or collapsed
      assert has_element?(view, "#system-node:not(.sc-adv)", ~r/\S/)

      assert view |> element("#open-history") |> render() =~
               "/browse/node/#{uuid(ctx.node_id)}/systems/mag5t_x"

      send_value_update(ctx.node_id, "magcur_x", "value", [42.5, %{t: @t}])
      eventually(fn -> has_element?(view, "#sv-current", "42.5") end)
    end

    test "an unknown node, an undeclared system and an entry without a view", ctx do
      open(ctx)

      for path <- [
            ~p"/systems/nonsense/mag5t_x",
            ~p"/systems/127.0.0.1:1/mag5t_x",
            ~p"/systems/#{topic(ctx.node_id)}/nope",
            ~p"/systems/#{topic(ctx.node_id)}/old_ps"
          ] do
        {:ok, view, _html} = live(ctx.conn, path)
        assert has_element?(view, "#system-unavailable"), path
        refute has_element?(view, "#sv-body")
      end
    end

    test "opened while the node's services are starting, shows the view once they are", ctx do
      node_id = ctx.node_id
      raw = description(node_id)
      seed_node_table(node_id, raw)
      start_supervised!({FakeNodeStatem, {node_id, node_state(node_id, raw), []}})

      {:ok, view, _html} = live(ctx.conn, ctx.path)
      assert has_element?(view, "#system-unavailable", "starting")

      broadcast("new_node", {:new_node, topic(node_id), node_state(node_id, raw)})
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      eventually(fn -> has_element?(view, "#sv-body") end)
    end

    test "another node stuck in its handshake does not delay the mount", ctx do
      stuck = unique_node_id()

      pid =
        start_supervised!({FakeNodeStatem, {stuck, node_state(stuck, description(stuck)), []}})

      :ok = :sys.suspend(pid)
      open(ctx)
      # it was not even asked
      assert Process.info(pid, :message_queue_len) == {:message_queue_len, 0}
    end
  end

  test "a new description re-matches the system in place", ctx do
    view = open(ctx)
    old = uuid(ctx.node_id)

    change_description(ctx.node_id, description(ctx.node_id))
    node_id = ctx.node_id
    assert_receive {:node_services_ready, ^node_id, new}, 5_000
    assert new != old

    eventually(fn -> render(view) =~ new end)
    assert has_element?(view, "#sv-body")
  end

  test "a disconnected node keeps the last values and disables writes", ctx do
    view = open(ctx)
    state = node_state(ctx.node_id, description(ctx.node_id), uuid(ctx.node_id))

    broadcast(
      "state_change",
      {:state_change, topic(ctx.node_id), %{state | state: :disconnected}}
    )

    eventually(fn -> has_element?(view, ~s(#system-connection[data-connected="false"])) end)
    assert has_element?(view, "#sv-current", "1.0")
    assert has_element?(view, "#sv-body input[name=value][disabled]")
  end

  test "a node whose client process was started again is not connected", ctx do
    view = open(ctx)
    state = node_state(ctx.node_id, description(ctx.node_id), uuid(ctx.node_id))
    eventually(fn -> has_element?(view, ~s(#system-connection[data-connected="true"])) end)

    # all it says before its handshake has ended
    broadcast("new_node", {:new_node, topic(ctx.node_id), %{state | state: :connected}})
    eventually(fn -> has_element?(view, ~s(#system-connection[data-connected="false"])) end)
    assert has_element?(view, "#sv-body input[name=value][disabled]")
  end

  test "a definitions load re-mounts the page with the new body", ctx do
    view = open(ctx)

    Application.put_env(:secant_service, :systems, [
      SecantServiceWeb.TestSystems.PowerSupplyOtherView
    ])

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.system_definitions(),
      {:system_definitions, 2}
    )

    {to, _flash} = assert_redirect(view, 2_000)
    {:ok, fresh, _html} = live(ctx.conn, to)
    assert has_element?(fresh, "#sv-other-body")
  end

  test "links to the node's dashboard, which opens on that node", ctx do
    view = open(ctx)

    {:ok, dashboard, _html} =
      view
      |> element("#system-header #open-dashboard")
      |> render_click()
      |> follow_redirect(ctx.conn)

    # the dashboard's history loads must not outlive the test's sandbox
    render_async(dashboard, 2_000)
    assert has_element?(dashboard, "#open-history[href*='#{uuid(ctx.node_id)}']")
  end

  test "has the role's plot, which takes live data and recording breaks", ctx do
    view = open(ctx)
    plot_id = Widgets.plot_id(uuid(ctx.node_id), "current")
    assert has_element?(view, "##{plot_id}")
    # a live plot has no time cursor
    refute has_element?(view, "[data-sv-cursor]")

    render_async(view, 2_000)
    assert_push_event(view, "echarts-data-" <> ^plot_id, %{option: _}, 2_000)

    # as PlotCache publishes them: each parameter's reports since the last batch
    send(view.pid, {:plot_data, session(ctx), [{"magcur_x", "value", [[2.0, %{t: @t}]]}]})
    render(view)

    assert_push_event(view, "extend-chart-" <> ^plot_id, %{seriesUpdates: [update | _]})
    assert [[_, 2.0]] = update.data

    # a recording break reaches the plot, which opens a gap there
    send(view.pid, {:recording, session(ctx), {:stopped, 1_700_000_200_000, "disconnected"}})
    render(view)

    assert_push_event(view, "gap-chart-" <> ^plot_id, %{
      kind: "open",
      ms: 1_700_000_200_000,
      reason: "disconnected"
    })
  end

  test "has the role's trend, which takes the live readings of value and target", ctx do
    view = open(ctx)
    id = Widgets.sparkline_id(uuid(ctx.node_id), "current")
    assert has_element?(view, ~s(##{id}[phx-hook="Sparkline"]))
    # the absent optional role has none
    refute has_element?(view, "#" <> Widgets.sparkline_id(uuid(ctx.node_id), "power"))

    # the history goes out once the hook is there: of now, so without an end
    view |> with_target("#" <> id) |> render_hook("spark-ready", %{})
    render_async(view, 2_000)
    assert_push_event(view, "spark-init-" <> ^id, history, 2_000)
    assert is_list(history["value"])
    refute Map.has_key?(history, :end)

    send(view.pid, {:plot_data, session(ctx), [{"magcur_x", "value", [[2.0, %{t: @t}]]}]})
    send(view.pid, {:plot_data, session(ctx), [{"magcur_x", "target", [[3.0, %{t: @t}]]}]})
    # a parameter the trend does not draw
    send(view.pid, {:plot_data, session(ctx), [{"magcur_x", "ramp", [[1.0, %{t: @t}]]}]})
    render(view)

    assert_push_event(view, "spark-add-" <> ^id, %{s: "value", p: [[1_700_000_100_000, 2.0]]})
    assert_push_event(view, "spark-add-" <> ^id, %{s: "target", p: [[1_700_000_100_000, 3.0]]})
    add = "spark-add-" <> id
    %{proxy: {ref, _topic, _}} = view
    refute_receive {^ref, {:push_event, ^add, %{s: "ramp"}}}
  end

  test "a trend can be of any numeric parameter, fed by that parameter's readings", ctx do
    view = open(ctx)
    uuid = uuid(ctx.node_id)
    id = Widgets.sparkline_id(uuid, "current", "target")
    assert id != Widgets.sparkline_id(uuid, "current")

    assert has_element?(
             view,
             ~s(##{id}[phx-hook="Sparkline"][data-label="target"][aria-label^="trend of target"])
           )

    # none for a parameter that is no number, or that the module does not have
    refute has_element?(view, "#" <> Widgets.sparkline_id(uuid, "current", "status"))
    refute has_element?(view, "#" <> Widgets.sparkline_id(uuid, "current", "nothing"))

    send(view.pid, {:plot_data, session(ctx), [{"magcur_x", "target", [[3.0, %{t: @t}]]}]})
    send(view.pid, {:plot_data, session(ctx), [{"magcur_x", "value", [[2.0, %{t: @t}]]}]})
    render(view)

    # its own readings are its line; the value's are not
    assert_push_event(view, "spark-add-" <> ^id, %{s: "value", p: [[1_700_000_100_000, 3.0]]})
    add = "spark-add-" <> id
    %{proxy: {ref, _topic, _}} = view
    refute_receive {^ref, {:push_event, ^add, %{p: [[_, 2.0]]}}}
  end

  test "a failing view body breaks only its page", ctx do
    view = open(ctx)
    Application.put_env(:secant_service, :systems, [SecantServiceWeb.TestSystems.RaisingBody])

    assert_raise RuntimeError, "broken body", fn -> live(ctx.conn, ctx.path) end

    # the dashboard of the same node still renders
    {:ok, dashboard, _html} = live(ctx.conn, ~p"/dashboard?node=#{topic(ctx.node_id)}")
    assert has_element?(dashboard, "#card-magcur_x")
    _ = view
  end

  describe "writes" do
    alias SecantServiceWeb.TestSystems.GasManifold

    setup ctx do
      Application.put_env(:secant_service, :systems, [PowerSupply, GasManifold])
      %{gas_path: ~p"/systems/#{topic(ctx.node_id)}/gas1"}
    end

    defp open_gas(ctx, opts \\ []) do
      node_id = ctx.node_id
      connect_manifold(node_id, [notify: self()] ++ opts)
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      {:ok, view, _html} = live(ctx.conn, ctx.gas_path)
      view
    end

    defp write(view, param, path, value),
      do:
        render_click(view, "sv_write", %{
          "role" => "manifold",
          "param" => param,
          "path" => path,
          "value" => value
        })

    defp changes(node_id),
      do: for({:change, _, _, _} = r <- FakeNodeStatem.requests(node_id), do: r)

    defp sent_value({:change, _module, _param, json}), do: Jason.decode!(json)

    defp writes(view), do: :sys.get_state(view.pid).socket.assigns.sys.writes

    defp drafts(view), do: :sys.get_state(view.pid).socket.assigns.sys.drafts

    defp field(path),
      do: Widgets.field_target("manifold", "value", path)

    defp state_of(view, param, path),
      do: Map.get(writes(view), Widgets.target("manifold", param, path))

    test "toggling a valve whose siblings are optional sends only that valve", ctx do
      view = open_gas(ctx)
      view |> element(~s(g[phx-value-param="valves"][phx-value-path="v3"])) |> render_click()

      assert_receive {:fake_request, _, {:change, "manifold1", "valves", json}}, 2_000
      assert Jason.decode!(json) == %{"v3" => true}
      refute Enum.any?(FakeNodeStatem.requests(ctx.node_id), &match?({:read, _, _}, &1))
    end

    test "a member with required siblings is sent in the value read fresh from the node", ctx do
      view = open_gas(ctx)
      fresh = %{"valves" => %{"v1" => true, "v2" => false, "v3" => false}, "pressure" => 2.0}

      FakeNodeStatem.set_reply(ctx.node_id, :read, fn {:read, m, p} ->
        {:reply, m, p, [fresh, %{t: 2.0}]}
      end)

      view |> element("button[role=switch][phx-value-path='valves.v3']") |> render_click()

      assert_receive {:fake_request, _, {:read, "manifold1", "value"}}, 2_000
      assert_receive {:fake_request, _, {:change, "manifold1", "value", _} = change}, 2_000
      assert sent_value(change) == put_in(fresh, ["valves", "v3"], true)
    end

    test "an out-of-range value and an invalid current value send nothing", ctx do
      view = open_gas(ctx)
      write(view, "setpoint", "", "120")
      assert render(view) =~ "100"
      refute_receive {:fake_request, _, {:change, _, _, _}}, 200

      FakeNodeStatem.set_reply(ctx.node_id, :read, fn {:read, m, p} ->
        {:reply, m, p,
         [%{"valves" => %{"v1" => true, "v2" => true, "v3" => true}, "pressure" => 250.0}, %{}]}
      end)

      write(view, "value", "valves.v3", "false")
      assert_receive {:fake_request, _, {:read, _, _}}, 2_000
      eventually(fn -> render(view) =~ "current value is invalid" end)
      assert changes(ctx.node_id) == []
    end

    test "the node's rejection is shown", ctx do
      view = open_gas(ctx)

      FakeNodeStatem.set_reply(
        ctx.node_id,
        :change,
        {:error, :change, "manifold1:setpoint", "RangeError", "too big", %{}}
      )

      write(view, "setpoint", "", "50")
      eventually(fn -> render(view) =~ "Rejected by node: RangeError" end)
    end

    test "a connection lost after sending is not reported as not sent", ctx do
      view = open_gas(ctx)

      # what the client answers to a request on the wire when the socket drops
      FakeNodeStatem.set_reply(ctx.node_id, :change, {:error, :disconnected})
      write(view, "setpoint", "", "50")
      eventually(fn -> render(view) =~ "may or may not have been applied" end)
      refute render(view) =~ "Not sent"
    end

    test "a double click sends one change", ctx do
      view = open_gas(ctx)
      FakeNodeStatem.hold(ctx.node_id, :change)
      write(view, "setpoint", "", "5")
      write(view, "setpoint", "", "6")
      assert_receive {:fake_request, _, {:change, _, _, _}}, 2_000
      FakeNodeStatem.release(ctx.node_id, :change)
      eventually(fn -> render(view) =~ "Accepted: 5" end)
      assert length(changes(ctx.node_id)) == 1
    end

    test "running a declared command", ctx do
      view = open(ctx)

      render_click(view, "sv_command", %{
        "role" => "current",
        "command" => "stop",
        "arg" => "x\nchange a:b 1"
      })

      eventually(fn ->
        {:do, "magcur_x", "stop", "null"} in FakeNodeStatem.requests(ctx.node_id)
      end)
    end

    @form "form:has(input[name='members[pressure]'])"

    # a change of one field, as the browser sends it
    defp change(view, path, raw),
      do:
        view
        |> form(@form)
        |> render_change(%{"_target" => ["members", path], "members" => %{path => raw}})

    test "a form sends its members in one change of the value read fresh", ctx do
      view = open_gas(ctx)
      fresh = %{"valves" => %{"v1" => false, "v2" => true, "v3" => false}, "pressure" => 2.0}

      FakeNodeStatem.set_reply(ctx.node_id, :read, fn {:read, m, p} ->
        {:reply, m, p, [fresh, %{t: 2.0}]}
      end)

      # the select shows the current member
      assert has_element?(view, "select[name='members[valves.v1]'] option[selected]", "false")
      change(view, "valves.v1", "true")

      view
      |> form(@form, %{"members" => %{"pressure" => "7.5", "valves.v1" => "true"}})
      |> render_submit()

      assert_receive {:fake_request, _, {:change, "manifold1", "value", _} = change}, 2_000

      assert sent_value(change) ==
               fresh |> Map.put("pressure", 7.5) |> put_in(["valves", "v1"], true)

      assert [_] = changes(ctx.node_id)
    end

    test "form drafting: empty fields and unchanged selects keep fresh values; moved-back and reached drafts clear",
         ctx do
      view = open_gas(ctx)
      fresh = %{"valves" => %{"v1" => true, "v2" => true, "v3" => false}, "pressure" => 2.0}

      FakeNodeStatem.set_reply(ctx.node_id, :read, fn {:read, m, p} ->
        {:reply, m, p, [fresh, %{t: 2.0}]}
      end)

      # moving a select away and back drops its draft
      change(view, "valves.v1", "true")
      assert Map.has_key?(drafts(view), field("valves.v1"))
      change(view, "valves.v1", "false")
      refute Map.has_key?(drafts(view), field("valves.v1"))

      # typing in pressure drafts only pressure; untouched select does not overwrite newer v1
      view
      |> form(@form)
      |> render_change(%{
        "_target" => ["members", "pressure"],
        "members" => %{"pressure" => "7.5"}
      })

      assert Map.has_key?(drafts(view), field("pressure"))
      refute Map.has_key?(drafts(view), field("valves.v1"))

      view
      |> form(@form, %{"members" => %{"pressure" => "7.5", "valves.v1" => "false"}})
      |> render_submit()

      assert_receive {:fake_request, _, {:change, "manifold1", "value", _} = c1}, 2_000
      assert sent_value(c1) == Map.put(fresh, "pressure", 7.5)
      eventually(fn -> not Map.has_key?(drafts(view), field("pressure")) end)

      # empty pressure field keeps fresh pressure while changing v1
      change(view, "valves.v1", "true")

      view
      |> form(@form, %{"members" => %{"pressure" => "", "valves.v1" => "true"}})
      |> render_submit()

      assert_receive {:fake_request, _, {:change, "manifold1", "value", _} = c2}, 2_000
      assert sent_value(c2) == put_in(fresh, ["valves", "v1"], true)
      eventually(fn -> not Map.has_key?(drafts(view), field("valves.v1")) end)

      # a select draft the node has reached is dropped on Set
      change(view, "valves.v1", "true")
      assert Map.has_key?(drafts(view), field("valves.v1"))

      :sys.replace_state(view.pid, fn state ->
        put_in(
          state.socket.assigns.sys.values[{"manifold", "value"}].data_report,
          [%{valves: %{v1: true, v2: true, v3: false}, pressure: 1.2}, %{t: 2.0}]
        )
      end)

      view
      |> form(@form, %{"members" => %{"pressure" => "3", "valves.v1" => "true"}})
      |> render_submit()

      assert_receive {:fake_request, _, {:change, "manifold1", "value", _} = c3}, 2_000
      assert sent_value(c3) == Map.put(fresh, "pressure", 3.0)
      refute Map.has_key?(drafts(view), field("valves.v1"))
    end

    test "form validation ignores _unused markers, flags invalid fields, and handles empty submit",
         ctx do
      view = open_gas(ctx)

      html =
        view
        |> form(@form)
        |> render_change(%{
          "_target" => ["members", "pressure"],
          "members" => %{"pressure" => "500", "_unused_valves.v1" => ""}
        })

      assert html =~ "input-error"
      assert %{error: error} = drafts(view)[field("pressure")]
      assert error

      html = view |> form(@form, %{"members" => %{"pressure" => "500"}}) |> render_submit()
      assert html =~ "Some fields are not valid"
      assert changes(ctx.node_id) == []

      # fixed: the form's error goes
      refute view
             |> form(@form)
             |> render_change(%{
               "_target" => ["members", "pressure"],
               "members" => %{"pressure" => "5"}
             }) =~ "Some fields are not valid"

      # empty form submit reports "Nothing to set"
      render_click(view, "sv_write", %{"role" => "manifold", "param" => "value", "path" => ""})

      assert %{error: "Nothing to set"} =
               drafts(view)[Widgets.form_target("manifold", "value", nil)]

      assert changes(ctx.node_id) == []
    end

    test "draft text survives live updates, clears on accept, and stays on rejection", ctx do
      view = open_gas(ctx)
      target = Widgets.target("manifold", "setpoint", nil)

      render_change(view, "sv_validate", %{
        "role" => "manifold",
        "param" => "setpoint",
        "path" => "",
        "value" => "4"
      })

      send_value_update(ctx.node_id, "manifold1", "setpoint", [3.0, %{t: @t}])
      eventually(fn -> render(view) =~ ~s(value="4") end)

      write(view, "setpoint", "", "4")
      eventually(fn -> match?({:ok, _}, state_of(view, "setpoint", "")) end)
      refute Map.has_key?(drafts(view), target)

      FakeNodeStatem.set_reply(
        ctx.node_id,
        :change,
        {:error, :change, "manifold1:setpoint", "RangeError", "too big", %{}}
      )

      write(view, "setpoint", "", "9")
      eventually(fn -> match?({:error, _}, state_of(view, "setpoint", "")) end)
      assert %{text: "9"} = drafts(view)[target]
    end

    test "forged write, form, validate, and command events send nothing", ctx do
      view = open_gas(ctx)

      for {path, fields} <- [
            {"valves.v1", %{"pressure" => "5"}},
            {"", %{"nope" => "5"}},
            {"", %{"pressure" => ["5"]}},
            {"", %{"" => "5"}}
          ] do
        render_click(view, "sv_write", %{
          "role" => "manifold",
          "param" => "value",
          "path" => path,
          "members" => fields
        })
      end

      render_click(view, "sv_write", %{
        "role" => "manifold",
        "param" => "status",
        "members" => %{"0" => "100"}
      })

      for params <- [
            %{"role" => "manifold", "param" => "status", "path" => "", "value" => "[100, \"x\"]"},
            %{"role" => "manifold", "param" => "secret", "path" => "", "value" => "1"},
            %{"role" => "manifold", "param" => "valves", "path" => "v9", "value" => "true"},
            %{"role" => "other", "param" => "valves", "path" => "v1", "value" => "true"},
            %{"value" => "1"},
            %{"role" => "manifold", "param" => "valves", "path" => ["v1"], "value" => "true"},
            %{"role" => "manifold", "param" => "setpoint", "path" => "", "value" => ["5"]},
            %{"role" => "manifold", "param" => "setpoint", "path" => ""}
          ] do
        render_click(view, "sv_write", params)
      end

      render_click(view, "sv_validate", %{
        "role" => "manifold",
        "param" => "setpoint",
        "value" => %{}
      })

      render_click(view, "sv_command", %{"role" => "manifold", "command" => "go"})
      render_click(view, "sv_command", %{"role" => "current", "command" => "stop"})
      render_click(view, "sv_command", %{"role" => "manifold"})
      render_click(view, "sv_command", %{"role" => "manifold", "command" => "stop", "arg" => %{}})
      render_click(view, "no_such_event", %{})

      assert has_element?(view, "#system-view")
      assert FakeNodeStatem.requests(ctx.node_id) == []
    end

    test "a page whose session the client has left sends nothing", ctx do
      view = open_gas(ctx)
      state = node_state(ctx.node_id, manifold_description(ctx.node_id))
      FakeNodeStatem.put_state(ctx.node_id, %{state | uuid: Ecto.UUID.generate()})

      write(view, "setpoint", "", "5")
      eventually(fn -> render(view) =~ "not connected" end)
      assert changes(ctx.node_id) == []
    end

    test "a paused node still takes writes", ctx do
      view = open_gas(ctx)
      {:ok, state} = SecantService.NodeControl.client_state(ctx.node_id)
      FakeNodeStatem.put_state(ctx.node_id, %{state | active: false})

      write(view, "setpoint", "", "5")
      assert_receive {:fake_request, _, {:change, "manifold1", "setpoint", "5"}}, 2_000
    end

    test "an invalid edit while a write is pending keeps the write's feedback", ctx do
      view = open_gas(ctx)
      FakeNodeStatem.hold(ctx.node_id, :change)
      write(view, "setpoint", "", "5")
      assert_receive {:fake_request, _, {:change, _, _, _}}, 2_000

      render_change(view, "sv_validate", %{
        "role" => "manifold",
        "param" => "setpoint",
        "path" => "",
        "value" => "abc"
      })

      FakeNodeStatem.release(ctx.node_id, :change)
      eventually(fn -> render(view) =~ "Accepted: 5" end)
    end

    test "a reply that never comes: the timeout clears the write and a retry is sent", ctx do
      Application.put_env(:secant_service, :system_view_write_timeout_ms, 50)
      view = open_gas(ctx)
      FakeNodeStatem.hold(ctx.node_id, :change)
      write(view, "setpoint", "", "5")
      eventually(fn -> render(view) =~ "No answer" end)

      write(view, "setpoint", "", "6")
      eventually(fn -> length(changes(ctx.node_id)) == 2 end)
      FakeNodeStatem.release(ctx.node_id, :change)
    end

    test "a late reply clears neither a newer write's state nor its lock", ctx do
      test_pid = self()

      Application.put_env(:secant_service, :system_view_task_starter, fn fun ->
        {:ok, pid} = Task.start(fun)
        send(test_pid, {:task, pid})
        {:ok, pid}
      end)

      Application.put_env(:secant_service, :system_view_write_timeout_ms, 100)
      view = open_gas(ctx)
      FakeNodeStatem.hold(ctx.node_id, :change)

      write(view, "valves", "v1", "true")
      assert_receive {:task, first}, 1_000
      assert_receive {:fake_request, _, {:change, _, "valves", ~s({"v1":true})}}, 2_000
      eventually(fn -> match?({:error, "No answer" <> _}, state_of(view, "valves", "v1")) end)

      # the second must not expire while the first's reply comes
      Application.put_env(:secant_service, :system_view_write_timeout_ms, 5_000)
      write(view, "valves", "v3", "true")
      assert_receive {:task, _second}, 1_000
      assert_receive {:fake_request, _, {:change, _, "valves", ~s({"v3":true})}}, 2_000

      ref = Process.monitor(first)
      FakeNodeStatem.release(ctx.node_id, :change, &match?({:change, _, _, ~s({"v1":true})}, &1))
      assert_receive {:DOWN, ^ref, :process, ^first, _}, 2_000
      _ = render(view)

      # the first's late reply changed nothing: the second is still pending
      # and still holds the lock
      assert {:pending, _} = state_of(view, "valves", "v3")
      assert {:error, "No answer" <> _} = state_of(view, "valves", "v1")
      write(view, "valves", "v2", "false")
      assert {:error, "Another change" <> _} = state_of(view, "valves", "v2")
      assert length(changes(ctx.node_id)) == 2

      FakeNodeStatem.release(ctx.node_id, :change)
      eventually(fn -> match?({:ok, "Accepted" <> _}, state_of(view, "valves", "v3")) end)
    end

    test "a write that expired during its read sends nothing", ctx do
      test_pid = self()

      Application.put_env(:secant_service, :system_view_task_starter, fn fun ->
        {:ok, pid} = Task.start(fun)
        send(test_pid, {:task, pid})
        {:ok, pid}
      end)

      Application.put_env(:secant_service, :system_view_write_timeout_ms, 100)
      view = open_gas(ctx)
      current = %{"valves" => %{"v1" => false, "v2" => true, "v3" => false}, "pressure" => 1.2}

      FakeNodeStatem.set_reply(ctx.node_id, :read, fn {:read, m, p} ->
        {:reply, m, p, [current, %{}]}
      end)

      FakeNodeStatem.hold(ctx.node_id, :read)

      write(view, "value", "valves.v3", "true")
      assert_receive {:task, first}, 1_000
      assert_receive {:fake_request, _, {:read, _, _}}, 2_000

      eventually(fn ->
        match?({:error, "No answer" <> _}, state_of(view, "value", "valves.v3"))
      end)

      # the second must not expire too
      Application.put_env(:secant_service, :system_view_write_timeout_ms, 5_000)
      write(view, "value", "valves.v3", "true")
      assert_receive {:task, second}, 1_000
      assert_receive {:fake_request, _, {:read, _, _}}, 2_000

      ref1 = Process.monitor(first)
      ref2 = Process.monitor(second)
      FakeNodeStatem.release(ctx.node_id, :read)
      assert_receive {:DOWN, ^ref1, :process, ^first, _}, 2_000
      assert_receive {:DOWN, ^ref2, :process, ^second, _}, 2_000
      assert length(changes(ctx.node_id)) == 1
    end

    test "another node stuck in its handshake does not delay a write", ctx do
      view = open_gas(ctx)
      stuck = unique_node_id()

      pid =
        start_supervised!({FakeNodeStatem, {stuck, node_state(stuck, description(stuck)), []}})

      :ok = :sys.suspend(pid)
      write(view, "setpoint", "", "5")
      assert_receive {:fake_request, _, {:change, _, "setpoint", "5"}}, 2_000
      # it was not even asked
      assert Process.info(pid, :message_queue_len) == {:message_queue_len, 0}
    end
  end

  describe "a view's component" do
    alias SecantServiceWeb.SystemView.Context
    alias SecantServiceWeb.TestSystems.SampleQueue

    setup ctx do
      Application.put_env(:secant_service, :systems, [SampleQueue])
      %{path: ~p"/systems/#{topic(ctx.node_id)}/queue1"}
    end

    defp open_queue(ctx), do: open(ctx, queue_description(ctx.node_id))

    # the DOM id of the view's component
    defp mover(ctx),
      do:
        Widgets.dom_id(%{location: Context.location(uuid(ctx.node_id), "queue1")}, [
          "queue",
          "mover"
        ])

    defp click_move(view, ctx),
      do: view |> element("##{mover(ctx)}-move") |> render_click()

    defp moves(node_id),
      do:
        for(
          {:do, "queue_mod", "_move", json} <- FakeNodeStatem.requests(node_id),
          do: Jason.decode!(json)
        )

    test "runs a declared command with the argument it built, shows outcome, and keeps state across updates",
         ctx do
      view = open_queue(ctx)
      id = mover(ctx)
      assert has_element?(view, "#sv-queue-body ##{id}-clicks", "0")

      click_move(view, ctx)

      eventually(fn -> moves(ctx.node_id) == [%{"ids" => ["a"], "position" => 0}] end)
      eventually(fn -> has_element?(view, "##{id}-run", "Done") end)
      assert has_element?(view, "##{id}-clicks", "1")

      send_value_update(ctx.node_id, "queue_mod", "value", [42.5, %{t: @t}])
      eventually(fn -> has_element?(view, "#sv-queue-value", "42.5") end)
      assert has_element?(view, "##{id}-clicks", "1")
    end

    test "a command the view does not declare, or a malformed one, sends nothing", ctx do
      view = open_queue(ctx)

      # as `SystemView.run_command/4` sends them
      uuid = SecantService.NodeSupervisor.running_uuid(ctx.node_id)
      move = ~s({"ids": [], "position": 0})
      send(view.pid, {:sv_command, "queue", "stop", nil, uuid})
      send(view.pid, {:sv_command, "other", "_move", move, uuid})
      send(view.pid, {:sv_command, "queue", "_move", %{"ids" => [], "position" => 0}, uuid})
      send(view.pid, {:sv_command, "queue", :_move, nil, uuid})
      # one meant for the session before
      send(view.pid, {:sv_command, "queue", "_move", move, Ecto.UUID.generate()})

      # a refusal starts no task: once the messages are handled, nothing can follow
      assert render(view) =~ mover(ctx)
      assert FakeNodeStatem.requests(ctx.node_id) == []
    end

    test "an invalid argument is not sent, and its error is shown by the component", ctx do
      view = open_queue(ctx)
      id = mover(ctx)

      # positions 0 and 1 are valid
      click_move(view, ctx)
      eventually(fn -> has_element?(view, "##{id}-run", "Done") end)
      click_move(view, ctx)
      eventually(fn -> length(moves(ctx.node_id)) == 2 end)
      eventually(fn -> has_element?(view, "##{id}-run", "Done") end)
      refute has_element?(view, "##{id}-invalid")

      click_move(view, ctx)
      assert has_element?(view, "##{id}-invalid")
      assert length(moves(ctx.node_id)) == 2
    end

    test "the node's error is shown by the component", ctx do
      view = open_queue(ctx)

      FakeNodeStatem.set_reply(
        ctx.node_id,
        :do,
        {:error, :do, "queue_mod:_move", "CommandFailed", "queue is locked", %{}}
      )

      click_move(view, ctx)

      eventually(fn ->
        has_element?(view, "##{mover(ctx)}-run", "Rejected by node: CommandFailed")
      end)
    end

    test "a second run while one is pending is not sent", ctx do
      view = open_queue(ctx)
      id = mover(ctx)
      FakeNodeStatem.hold(ctx.node_id, :do)

      click_move(view, ctx)
      eventually(fn -> length(moves(ctx.node_id)) == 1 end)
      assert has_element?(view, "##{id}-run", "Running")

      click_move(view, ctx)
      assert has_element?(view, "##{id}-clicks", "2")

      FakeNodeStatem.release(ctx.node_id, :do)
      eventually(fn -> has_element?(view, "##{id}-run", "Done") end)
      assert moves(ctx.node_id) == [%{"ids" => ["a"], "position" => 0}]
    end

    test "nothing is sent while the node is disconnected", ctx do
      view = open_queue(ctx)
      id = mover(ctx)
      state = node_state(ctx.node_id, queue_description(ctx.node_id), uuid(ctx.node_id))

      broadcast(
        "state_change",
        {:state_change, topic(ctx.node_id), %{state | state: :disconnected}}
      )

      eventually(fn -> has_element?(view, "##{id}-move[disabled]") end)

      # the event, however the browser came to send it
      view |> with_target("##{id}") |> render_click("move", %{})
      assert has_element?(view, "##{id}-clicks", "1")
      assert FakeNodeStatem.requests(ctx.node_id) == []
    end

    test "starts anew after a definitions load", ctx do
      view = open_queue(ctx)
      id = mover(ctx)
      click_move(view, ctx)
      assert has_element?(view, "##{id}-clicks", "1")

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        SecantService.Topics.system_definitions(),
        {:system_definitions, 2}
      )

      {to, _flash} = assert_redirect(view, 2_000)
      {:ok, fresh, _html} = live(ctx.conn, to)
      render_async(fresh, 2_000)
      assert has_element?(fresh, "##{id}-clicks", "0")
    end
  end

  describe "live value freshness and pollinterval tracking" do
    test "tracks role pollinterval without declaring it in reads and refreshes timestamps on steady polling",
         ctx do
      prev_t_interval = Application.get_env(:secant_service, :values_timestamp_publish_interval)
      Application.put_env(:secant_service, :values_timestamp_publish_interval, 0)

      on_exit(fn ->
        if is_nil(prev_t_interval),
          do: Application.delete_env(:secant_service, :values_timestamp_publish_interval),
          else:
            Application.put_env(
              :secant_service,
              :values_timestamp_publish_interval,
              prev_t_interval
            )
      end)

      raw =
        ctx.node_id
        |> description()
        |> put_in([:modules, :magcur_x, :accessibles, :pollinterval], %{
          datainfo: %{type: "double", unit: "s"},
          description: "poll interval",
          readonly: false
        })

      view = open(ctx, raw)

      old_t = System.system_time(:second) - 120.0
      fresh_t = System.system_time(:second) - 1.0

      # PowerSupply does not declare pollinterval in reads, yet pollinterval updates the threshold
      send_value_update(ctx.node_id, "magcur_x", "pollinterval", [2.0, %{t: fresh_t}])
      send_value_update(ctx.node_id, "magcur_x", "value", [42.5, %{t: old_t, e: 0.02}])

      eventually(fn ->
        has_element?(
          view,
          ~s(#sv-current [data-value-stale="true"][data-threshold-ms="20000"]),
          "42.5"
        )
      end)

      # Same value with a fresher timestamp updates the widget and clears staleness
      send_value_update(ctx.node_id, "magcur_x", "value", [42.5, %{t: fresh_t, e: 0.02}])

      eventually(fn ->
        has_element?(
          view,
          ~s(#sv-current [data-value-stale="false"][data-threshold-ms="20000"]),
          "42.5"
        )
      end)

      # Live pollinterval change updates the threshold without declaring pollinterval in reads
      send_value_update(ctx.node_id, "magcur_x", "pollinterval", [5.0, %{t: fresh_t}])

      eventually(fn ->
        has_element?(view, ~s(#sv-current [data-threshold-ms="50000"]))
      end)
    end
  end
end
