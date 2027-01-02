defmodule SecantServiceWeb.DashboardLiveTest do
  @moduledoc """
  The dashboard must follow a node through description changes: show the new
  module tree, drop removed modules and keep receiving live values.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  alias SecantService.SecNodes
  alias SecantServiceWeb.DashboardLive.Index

  @desc_a %{"temp" => ["value", "status", "target"], "press" => ["value", "status"]}
  @desc_b %{"temp" => ["value", "status", "target"], "flow" => ["value", "status"]}

  setup %{conn: conn} do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    node_id = unique_node_id()
    {:ok, conn: conn, node_id: node_id, path: "/dashboard?node=#{topic(node_id)}"}
  end

  defp connect_and_wait(node_id, modules) do
    state = connect_node(node_id, raw_description("eq-#{elem(node_id, 1)}", modules))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    state
  end

  # Waits for the history queries of the page: a reload cancels unfinished
  # ones, and a query killed mid-flight breaks the shared sandbox connection.
  defp open_dashboard(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  # The view handles messages in order, so a render after the broadcast has
  # seen everything broadcast before it.
  defp rerender(view), do: render(view) && view

  # The static render runs in the process of the HTTP request (here: the
  # test), which a keep-alive connection keeps around.
  test "the static render subscribes to nothing", %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    before = Registry.keys(SecantService.PubSub, self())

    assert html_response(get(conn, path), 200) =~ "rail-temp"

    assert Registry.keys(SecantService.PubSub, self()) == before
    assert Registry.keys(:secant_client_pubsub, self()) == []
  end

  test "loads the trends of all cards in one query", %{conn: conn, node_id: node_id, path: path} do
    state = connect_and_wait(node_id, @desc_a)
    at = DateTime.add(DateTime.utc_now(), -60)
    stored = %{{"temp", "value"} => 1.5, {"temp", "target"} => 2.5, {"press", "value"} => 3.5}

    for parameter <- SecNodes.parameters_of_node!(state.uuid),
        value = stored[{parameter.module.name, parameter.name}],
        do: insert_readings!(parameter, [{value, at}])

    test = self()

    :telemetry.attach(
      {__MODULE__, test},
      [:secant_service, :repo, :query],
      fn _event, _measurements, %{query: query}, _config -> send(test, {:query, query}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach({__MODULE__, test}) end)

    view = open_dashboard(conn, path)

    # value and target of one module, the value of the other
    ids =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[phx-hook=Sparkline]")
      |> LazyHTML.attribute("id")

    assert length(ids) == 2

    drawn =
      for id <- ids, into: %{} do
        view |> with_target(~s([id="#{id}"])) |> render_hook("spark-ready", %{})
        assert_push_event(view, "spark-init-" <> ^id, history, 2_000)

        module = Enum.find(["temp", "press"], &(id =~ &1))

        {module,
         Map.new(history, fn {series, p} -> {series, p |> List.last() |> List.last()} end)}
      end

    # each ends with its own reading
    assert drawn == %{
             "temp" => %{"value" => 1.5, "target" => 2.5},
             "press" => %{"value" => 3.5}
           }

    # besides those of the open plot
    queries = queries()
    assert [_trends] = Enum.filter(queries, &(&1 =~ "time_bucket"))
    refute Enum.any?(queries, &(&1 =~ ~r/count\(.*"readings"/s))
  end

  test "delivers all live card trends in one batched event", %{
    conn: conn,
    node_id: node_id,
    path: path
  } do
    state = connect_and_wait(node_id, @desc_a)
    at = DateTime.add(DateTime.utc_now(), -60)
    stored = %{{"temp", "value"} => 1.5, {"temp", "target"} => 2.5, {"press", "value"} => 3.5}

    for parameter <- SecNodes.parameters_of_node!(state.uuid),
        value = stored[{parameter.module.name, parameter.name}],
        do: insert_readings!(parameter, [{value, at}])

    view = open_dashboard(conn, path)

    ids =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[phx-hook=Sparkline][data-batched-ready=true]")
      |> LazyHTML.attribute("id")

    assert length(ids) == 2

    render_hook(view, "live-trends-ready", %{"ids" => ids})
    assert_push_event(view, "live-trends-init", histories, 2_000)

    drawn =
      for {id, history} <- histories, into: %{} do
        module = Enum.find(["temp", "press"], &(id =~ &1))

        {module,
         Map.new(history, fn {series, p} -> {series, p |> List.last() |> List.last()} end)}
      end

    assert drawn == %{
             "temp" => %{"value" => 1.5, "target" => 2.5},
             "press" => %{"value" => 3.5}
           }

    # asking again after delivery (e.g. a remount) reloads and delivers again
    render_hook(view, "live-trends-ready", %{"ids" => ids})
    assert_push_event(view, "live-trends-init", reloaded, 2_000)
    assert Map.keys(reloaded) |> Enum.sort() == Enum.sort(ids)
  end

  test "batches live sparkline appends into one event and compresses flat trend runs", %{
    conn: conn,
    node_id: node_id,
    path: path
  } do
    state = connect_and_wait(node_id, @desc_a)
    now = DateTime.utc_now()

    temp_val =
      SecNodes.parameters_of_node!(state.uuid)
      |> Enum.find(&(&1.module.name == "temp" and &1.name == "value"))

    insert_readings!(temp_val, [
      {10.0, DateTime.add(now, -120)},
      {10.0, DateTime.add(now, -90)},
      {10.0, DateTime.add(now, -60)},
      {10.0, DateTime.add(now, -30)}
    ])

    view = open_dashboard(conn, path)
    temp_spark = "spark:#{state.uuid}:127.0.0.1:#{elem(node_id, 1)}:temp"
    press_spark = "spark:#{state.uuid}:127.0.0.1:#{elem(node_id, 1)}:press"

    render_hook(view, "live-trends-ready", %{"ids" => [temp_spark]})
    assert_push_event(view, "live-trends-init", %{^temp_spark => %{"value" => pts}}, 2_000)
    assert length(pts) == 2
    assert Enum.all?(pts, fn [_t, v] -> v == 10.0 end)

    t1 = 1_700_000_010.0
    t2 = 1_700_000_012.0

    send(
      view.pid,
      {:plot_data, {node_id, state.uuid},
       [
         {"temp", "value", [[11.0, %{t: t1}], [99.0, %{t: 1.0e308}]]},
         {"temp", "target", [[12.0, %{t: t1}]]},
         {"press", "value", [[1.25, %{t: t2}]]}
       ]}
    )

    assert_push_event(view, "live-trends-add", adds, 2_000)

    assert adds == %{
             temp_spark => %{
               "value" => [[trunc(t1 * 1000), 11.0]],
               "target" => [[trunc(t1 * 1000), 12.0]]
             },
             press_spark => %{
               "value" => [[trunc(t2 * 1000), 1.25]]
             }
           }
  end

  defp queries do
    receive do
      {:query, query} -> [query | queries()]
    after
      0 -> []
    end
  end

  test "links the cfg file of the node and the class of a module",
       %{conn: conn, node_id: node_id, path: path} do
    cfg = "https://codebase.helmholtz.cloud/hzb/secop/demo/-/blob/c0ffee/frappy-cfg/demo_cfg.py"

    extra =
      "https://codebase.helmholtz.cloud/hzb/secop/demo/-/blob/c0ffee/frappy-cfg/extra_cfg.py"

    class = "https://codebase.helmholtz.cloud/hzb/secop/demo/-/blob/c0ffee/src/demo.py#L3"

    # as nodebook declares them: {url, state}, a list of them for several cfg files
    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(@desc_a)
      |> Map.merge(%{
        _cfg_url: [%{url: cfg, state: "clean"}, %{url: extra, state: "unpushed"}],
        implementor: "hzb.de"
      })
      |> put_in([:modules, :temp, :_implementation_url], %{url: class, state: "dirty"})
      |> put_in([:modules, :temp, :implementor], "helmholtz-berlin.de")
      # a malformed state must not break the page either
      |> put_in([:modules, :press, :_implementation_url], %{
        url: "javascript:alert(1)",
        state: %{bogus: 1}
      })

    connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    view = open_dashboard(conn, path <> "&module=temp")

    assert has_element?(view, ~s(#cfg-url-0[href="#{cfg}"][target="_blank"]), "demo_cfg.py")
    assert has_element?(view, ~s(#cfg-url-1[href="#{extra}"]), "extra_cfg.py")
    assert has_element?(view, ~s(#implementation-url[href="#{class}"]), "test.temp")
    # a file that is not the one running, or not pushed, is marked
    assert has_element?(view, "#cfg-urls .badge", "unpushed")
    refute has_element?(view, "#cfg-urls .badge", "dirty")
    assert has_element?(view, "#module-implementation .badge", "dirty")
    # the SECoP `implementor`s (who defines the custom extensions) are not the class
    assert has_element?(view, "#node-implementor", "hzb.de")
    assert has_element?(view, "#module-implementation #implementation-url")
    assert has_element?(view, "#inspector dd", "helmholtz-berlin.de")
    # shown as the implementation's link, not again as a custom property
    refute has_element?(view, "#inspector dt", "implementation_url")

    # only http(s) URLs become links
    render_patch(view, path <> "&module=press")
    refute has_element?(view, "#implementation-url")
    refute has_element?(view, ~s(a[href^="javascript:"]))
  end

  test "folds away what the node means for advanced users, unless it is on screen",
       %{conn: conn, node_id: node_id, path: path} do
    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(@desc_a)
      |> put_in([:modules, :press, :visibility], "expert")
      |> put_in([:modules, :temp, :accessibles, :value, :visibility], "ww-")

    connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    view = open_dashboard(conn, path <> "&module=temp")

    # the class hides it in the browser, which knows the switch
    assert has_element?(view, "#rail-press.sc-adv")
    assert has_element?(view, "#card-press.sc-adv")
    refute has_element?(view, "#card-temp.sc-adv")
    assert has_element?(view, "#rail-folded.sc-plain", "1 advanced module hidden")
    assert has_element?(view, "#grid-folded.sc-plain", "1 advanced module hidden")
    assert has_element?(view, ~s(#inspector [id^="param-row:"][id$=":temp:value"].sc-adv))
    refute has_element?(view, ~s(#inspector [id^="param-row:"][id$=":temp:target"].sc-adv))
    assert has_element?(view, ~s(#advanced-switch[role="switch"][data-choice="advanced"]))

    render_patch(view, path <> "&module=press")
    render_async(view)
    refute has_element?(view, "#rail-press.sc-adv")
    refute has_element?(view, "#rail-folded")
    refute has_element?(view, "#grid-folded")
  end

  test "several groups have headings, or their names on the cards, as the user chose",
       %{conn: conn, node_id: node_id, path: path} do
    modules = Map.new(~w(heater valve pump expert), &{&1, ["value"]})

    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(modules)
      |> put_in([:modules, :heater, :group], "cryo_stage")
      |> put_in([:modules, :valve, :group], "cryo_stage")
      |> put_in([:modules, :valve, :visibility], "expert")
      |> put_in([:modules, :expert, :group], "service")
      |> put_in([:modules, :expert, :visibility], "expert")

    state = connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    view = open_dashboard(conn, path <> "&module=pump")

    cryo = ~s(#module-grid section[aria-label="Cryo Stage"])
    # the classes show one or the other in the browser, which knows the choice
    assert has_element?(view, cryo <> " h2.sc-grouped:not(.sc-adv)", "Cryo Stage")
    # one of its two is only shown with the advanced details
    assert has_element?(view, cryo <> " h2 .sc-plain", "1")
    assert has_element?(view, cryo <> " h2 .sc-adv", "2")
    assert has_element?(view, "#card-heater header .sc-ungrouped", "Cryo Stage")
    assert has_element?(view, ~s(#module-grid section[aria-label="Ungrouped"] h2.sc-grouped))
    refute has_element?(view, "#card-pump [data-group-name]")

    for value <- ~w(on off) do
      switch = ~s(#module-groups button[data-choice="groups"][data-value="#{value}"])
      assert has_element?(view, switch)
    end

    # nothing of this group shows without them, so its heading does not either
    assert has_element?(view, ~s(#module-grid section[aria-label="Service"] h2.sc-grouped.sc-adv))

    # the list at the side keeps its groups either way
    assert has_element?(
             view,
             "#module-rail [data-module-group] > div:not([class*=grouped])",
             "Cryo"
           )

    {:ok, history, _html} = live(conn, "/browse/node/#{state.uuid}")
    render_async(history)
    assert has_element?(history, "#node-header")
    refute has_element?(history, "#module-groups")
  end

  test "a single group has no heading, its cards name it",
       %{conn: conn, node_id: node_id, path: path} do
    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(%{"heater" => ["value"]})
      |> put_in([:modules, :heater, :group], "cryo_stage")

    connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    view = open_dashboard(conn, path)

    refute has_element?(view, "#module-grid h2")
    refute has_element?(view, "#module-groups")
    assert has_element?(view, "#card-heater [data-group-name]:not(.sc-ungrouped)", "Cryo Stage")
  end

  test "without groups there is neither a heading nor a switch",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    assert has_element?(view, "#module-grid [data-card]")
    refute has_element?(view, "#module-grid h2")
    refute has_element?(view, "#module-groups")
    refute has_element?(view, "[data-group-name]")
  end

  test "a folded module shows while its status is an alarm or cannot be read",
       %{conn: conn, node_id: node_id, path: path} do
    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(@desc_a)
      |> put_in([:modules, :press, :visibility], "expert")

    state = connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    view = open_dashboard(conn, path <> "&module=temp")
    folded? = fn -> has_element?(view, "#card-press.sc-adv") end

    send_value_update(node_id, "press", "status", [[100, "ok"], %{t: 1_700_000_300.0}])
    eventually(fn -> has_element?(view, "#card-press[data-status=idle]") end)
    assert folded?.()

    broadcast(
      "value_update:" <> topic(node_id),
      {:error_update, "press", "status", ["CommunicationFailed", "no answer", %{}]}
    )

    eventually(fn -> has_element?(view, "#card-press[data-status=error]") end)
    refute folded?.()
    refute has_element?(view, "#rail-press.sc-adv")
    assert has_element?(view, "#status-summary", "1 error")

    send_value_update(node_id, "press", "status", [[400, "leak"], %{t: 1_700_000_400.0}])
    eventually(fn -> has_element?(view, "#card-press", ~r/leak/i) end)

    # an alarm stays in view when the connection is lost
    disconnect_node(state)
    eventually(fn -> has_element?(view, "#card-press[data-stale=true]") end)
    refute folded?.()

    update_node(state)
    send_value_update(node_id, "press", "status", [[100, "ok"], %{t: 1_700_000_500.0}])
    eventually(folded?)
  end

  test "follows a reconnect with a changed description and keeps receiving live values",
       %{conn: conn, node_id: node_id, path: path} do
    old = connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    assert has_element?(view, "#rail-temp")
    assert has_element?(view, "#rail-press")
    assert has_element?(view, "#uuid-#{old.uuid}")

    new = change_description(node_id, raw_description("eq-b", @desc_b))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    rerender(view)

    assert has_element?(view, "#rail-flow")
    refute has_element?(view, "#rail-press")
    assert has_element?(view, "#uuid-#{new.uuid}")
    refute has_element?(view, "#uuid-#{old.uuid}")
    # The tab of the shown node stays highlighted (compared by node, not uuid)
    assert has_element?(view, "#node-tab-#{escape(topic(node_id))}[aria-current=true]")

    # A status update on a module that only exists in the new description
    refute has_element?(view, "#status-summary", "busy")
    send_value_update(node_id, "flow", "status", [[300, "moving"], %{t: 1_700_000_300.0}])
    eventually(fn -> has_element?(view, "#status-summary", "1 busy") end)
  end

  test "shows a node whose services come up after the page was opened",
       %{conn: conn, node_id: node_id, path: path} do
    # Known to the client, but the service side has not caught up yet
    raw = raw_description("eq-late", @desc_a)
    seed_node_table(node_id, raw)
    state = node_state(node_id, raw)
    start_supervised!({FakeNodeStatem, {node_id, state, []}})

    view = open_dashboard(conn, path)
    refute has_element?(view, "#rail-temp")

    broadcast("new_node", {:new_node, topic(node_id), state})
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    assert has_element?(rerender(view), "#rail-temp")
  end

  test "stays usable when a plotted parameter disappears",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=press")
    render_hook(view, "plot_parameter", %{"param" => "value"})
    render_async(view)

    change_description(node_id, raw_description("eq-b", @desc_b))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    rerender(view)

    refute has_element?(view, "#rail-press")
    assert has_element?(view, "#inspector")
  end

  @tag :capture_log
  test "shows a value with an impossible timestamp, with its plot open",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=temp")
    send_value_update(node_id, "temp", "value", [41.5, %{t: 1.0e308}])
    SecantService.PlotCache.flush(node_id)
    assert eventually(fn -> render(view) =~ "41.5" end)

    # and opened with it as the current value
    view = open_dashboard(conn, path <> "&module=temp")
    assert render(view) =~ "41.5"
  end

  test "a burst of value updates ends on the latest value",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    for i <- 1..50,
        do: send_value_update(node_id, "temp", "value", [i + 0.5, %{t: 1_700_000_000.0 + i}])

    assert eventually(fn -> render(view) =~ "50.5" end)
    refute render(view) =~ "49.5"
  end

  test "live values reach every module card and the inspector of the selected module",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=temp")

    send_value_update(node_id, "press", "value", [7.25, %{t: 1_700_000_001.0}])
    send_value_update(node_id, "temp", "value", [3.75, %{t: 1_700_000_002.0}])

    assert eventually(fn -> has_element?(view, "#card-press", "7.25") end)

    inspector_row = "#" <> escape("param-row:dash_parameter:#{topic(node_id)}:temp:value")
    assert eventually(fn -> has_element?(view, inspector_row, "3.75") end)

    assert has_element?(view, "#card-temp", "3.75")

    # the inspector follows a change of the selected module
    render_patch(view, path <> "&module=press")
    send_value_update(node_id, "press", "value", [8.5, %{t: 1_700_000_003.0}])
    press_row = "#" <> escape("param-row:dash_parameter:#{topic(node_id)}:press:value")
    assert eventually(fn -> has_element?(view, press_row, "8.5") end)
  end

  # logs the error update
  @tag :capture_log
  test "a value and the error reported after it are shown together, live and on reload",
       %{conn: conn, node_id: {host, port} = node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=temp")

    send_value_update(node_id, "temp", "value", [3.75, %{t: 1_700_000_002.0}])

    Phoenix.PubSub.broadcast(
      :secant_client_pubsub,
      "error_update:#{host}:#{port}",
      {:error_update, "temp", "value", ["HardwareError", "sensor unplugged", %{}]}
    )

    row = "#" <> escape("param-row:dash_parameter:#{topic(node_id)}:temp:value")
    assert eventually(fn -> has_element?(view, row, "HardwareError: sensor unplugged") end)
    assert has_element?(view, row, "3.75")

    reloaded = open_dashboard(conn, path <> "&module=temp")
    assert has_element?(reloaded, row, "HardwareError: sensor unplugged")
    assert has_element?(reloaded, row, "3.75")
  end

  test "a status error report is shown and keeps the page alive",
       %{conn: conn, node_id: {host, port} = node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    for _ <- 1..3 do
      Phoenix.PubSub.broadcast(
        :secant_client_pubsub,
        "error_update:#{host}:#{port}",
        {:error_update, "temp", "status", ["HardwareError", "sensor unplugged", %{}]}
      )
    end

    assert eventually(fn -> render(view) =~ "HardwareError: sensor unplugged" end)

    # a remount reads the error from the services' table
    assert {:ok, _view, _html} = live(conn, path)
  end

  test "hidden nodes stay hidden when switching to another node",
       %{conn: conn, node_id: node_id, path: path} do
    other_id = unique_node_id()
    connect_and_wait(node_id, @desc_a)
    connect_and_wait(other_id, @desc_b)
    view = open_dashboard(conn, path)

    view
    |> element("#node-tabs button[aria-label='Hide Eq-#{elem(node_id, 1)}']")
    |> render_click()

    refute has_element?(view, "#node-tab-#{escape(topic(node_id))}")

    view |> element("#node-tab-#{escape(topic(other_id))}") |> render_click()
    assert_patch(view, "/dashboard?node=#{URI.encode_www_form(topic(other_id))}")
    render_async(view)

    assert has_element?(view, "#node-tab-#{escape(topic(other_id))}[aria-current=true]")
    assert has_element?(view, "#rail-flow")
    refute has_element?(view, "#node-tab-#{escape(topic(node_id))}")
    assert has_element?(view, "#hidden-nodes-btn")
  end

  test "a malformed node link does not crash the page", %{conn: conn, node_id: node_id} do
    connect_and_wait(node_id, @desc_a)

    for bad <- ["a:b", "nohost", ":1234", "host:99999"] do
      assert {:ok, _view, _html} = live(conn, "/dashboard?node=" <> URI.encode_www_form(bad))
    end
  end

  test "connect-node rejects an invalid port", %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    render_hook(view, "connect-node", %{"host" => "localhost", "port" => "abc"})
    render_hook(view, "connect-node", %{"host" => "", "port" => "10800"})

    assert has_element?(view, "#node-header")
    # in the form, not a flash: the modal dialog would cover the flash
    assert has_element?(view, "#connect-node-modal-error", "between 1 and 65535")
    # what was typed stays, so it can be corrected
    assert has_element?(view, ~s(#connect-node-modal-port[value="10800"]))
  end

  # assets/js/card_click.mjs presses it for a click elsewhere on the card
  test "each card has one button that a click on the card presses",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    for module <- ["temp", "press"] do
      open = "#card-#{module}[data-card] [data-card-open]"
      # `element/2` raises for more than one
      view |> element(open) |> render_click()
      assert assert_patch(view) =~ "&module=#{module}"
      render_async(view)
    end
  end

  test "a manual connect reports its own failure in the form, others as a flash",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    # a port nothing listens on
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    view |> element("#connect-btn") |> render_click()

    view
    |> element("#connect-node-modal-form")
    |> render_submit(%{"host" => "127.0.0.1", "port" => "#{port}"})

    # another node failing is not this attempt, whenever it arrives
    send(view.pid, {:new_node, "10.9.9.9:1", :connection_failed})

    eventually(fn ->
      has_element?(view, "#connect-node-modal-error", "Could not connect to 127.0.0.1:#{port}")
    end)

    assert has_element?(view, "#flash-error", "10.9.9.9:1")
    refute has_element?(view, "#connect-node-modal-error", "10.9.9.9")
    refute has_element?(view, "#connect-node-modal-pending")
  end

  # a socket of a tab that is connecting to 127.0.0.1:5 through the modal
  defp connecting_socket(assigns \\ %{}) do
    %Phoenix.LiveView.Socket{
      assigns:
        Map.merge(
          %{
            __changed__: %{},
            flash: %{},
            errors: [],
            flash_refs: %{},
            active_nodes: %{{~c"10.0.0.1", 1} => %{}},
            show_connect_modal: true,
            connecting: "127.0.0.1:5",
            connect_ref: make_ref(),
            connect_error: nil
          },
          assigns
        )
    }
  end

  test "another node's failure leaves this tab's connect attempt alone" do
    socket = connecting_socket()

    {:noreply, socket} = Index.handle_info({:new_node, "10.9.9.9:1", :connection_failed}, socket)
    assert socket.assigns.connecting == "127.0.0.1:5"
    assert socket.assigns.connect_error == nil
    assert socket.assigns.flash["error"] =~ "10.9.9.9:1"

    {:noreply, socket} = Index.handle_info({:new_node, "127.0.0.1:5", :connection_failed}, socket)
    assert socket.assigns.connecting == nil
    assert socket.assigns.connect_ref == nil
    assert socket.assigns.connect_error =~ "Could not connect to 127.0.0.1:5"
  end

  # of a node that is not listed (any more), so by its address
  @failed {:command_failed, {~c"10.0.0.9", 1}, "motor:stop: failed"}

  defp time_up(socket), do: {:clear_flash, :info, socket.assigns.flash_refs.info}

  defp errors(socket), do: for({_id, text} <- socket.assigns.errors, do: text)

  test "the error of a command stays until it is closed, a notice does not" do
    socket = connecting_socket()
    {:noreply, socket} = Index.handle_info({:put_flash, [:info, "go done"]}, socket)
    {:noreply, socket} = Index.handle_info(@failed, socket)
    assert socket.assigns.flash == %{"info" => "go done"}

    {:noreply, socket} = Index.handle_info(time_up(socket), socket)
    assert socket.assigns.flash == %{}
    assert errors(socket) == ["10.0.0.9:1, motor:stop: failed"]
  end

  test "a notice is not taken away by the time of an earlier one" do
    socket = connecting_socket()
    {:noreply, socket} = Index.handle_info({:put_flash, [:info, "go done"]}, socket)
    earlier = time_up(socket)

    # the same words again are a message of their own
    for text <- ["stop done", "go done"] do
      {:noreply, socket} = Index.handle_info({:put_flash, [:info, text]}, socket)
      {:noreply, socket} = Index.handle_info(earlier, socket)
      assert socket.assigns.flash == %{"info" => text}
    end
  end

  test "the errors of several commands stay together, each once" do
    second = {:command_failed, {~c"10.0.0.8", 1}, "motor:go: too hot"}

    socket =
      for message <- [@failed, second, second, @failed], reduce: connecting_socket() do
        socket -> message |> Index.handle_info(socket) |> elem(1)
      end

    assert errors(socket) == ["10.0.0.8:1, motor:go: too hot", "10.0.0.9:1, motor:stop: failed"]
  end

  test "the same error of two nodes of one equipment is kept for each" do
    nodes = for n <- 1..2, into: %{}, do: {{~c"10.0.0.#{n}", 1}, %{equipment_id: "lab"}}

    socket =
      for {node_id, _} <- nodes, reduce: connecting_socket(%{active_nodes: nodes}) do
        socket ->
          {:command_failed, node_id, "motor:stop: failed"}
          |> Index.handle_info(socket)
          |> elem(1)
      end

    assert errors(socket) ==
             ["Lab (10.0.0.1:1), motor:stop: failed", "Lab (10.0.0.2:1), motor:stop: failed"]
  end

  test "an error stays when another module is opened", %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    # with the equipment it is of: other equipment can have the same module
    send(view.pid, {:command_failed, node_id, "temp:stop: failed"})
    name = SecantService.Util.display_name("eq-#{elem(node_id, 1)}")
    origin = "#{name} (#{topic(node_id)})"
    assert has_element?(view, "#errors [role=alert]", "#{origin}, temp:stop: failed")
    send(view.pid, {:command_failed, node_id, "temp:go: failed"})

    render_click(view, "select_module", %{"module" => "press"})
    assert_patch(view)
    render_async(view)
    assert has_element?(view, "#errors [role=alert]", "temp:stop: failed")

    # each is closed by itself
    view |> element("#errors [role=alert]", "temp:stop: failed") |> render_click()
    refute has_element?(view, "#errors", "temp:stop: failed")
    assert has_element?(view, "#errors", "temp:go: failed")
    view |> element("#errors [role=alert]") |> render_click()
    refute has_element?(view, "#errors")
  end

  test "the description JSON stays as the user left it, per module",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    json = fn module -> ~s(details[id="description-json:#{topic(node_id)}:#{module}"]) end
    kept = ~s|[phx-mounted*="ignore_attrs"][phx-mounted*="open"]:not([open])|

    view = open_dashboard(conn, path <> "&module=temp")
    assert has_element?(view, json.("temp") <> kept)

    # another element, so that of the other module starts closed
    render_click(view, "select_module", %{"module" => "press"})
    assert_patch(view)
    render_async(view)
    refute has_element?(view, json.("temp"))
    assert has_element?(view, json.("press") <> kept)
  end

  test "a failed connect with no form on screen is an error that stays" do
    socket = connecting_socket(%{show_connect_modal: false})

    {:noreply, socket} = Index.handle_info({:new_node, "127.0.0.1:5", :connection_failed}, socket)
    assert socket.assigns.connecting == nil
    assert socket.assigns.connect_error == nil
    assert [error] = errors(socket)
    assert error =~ "Could not connect to 127.0.0.1:5"
  end

  test "a failed connect from the empty page shows next to that form" do
    socket = connecting_socket(%{show_connect_modal: false, active_nodes: %{}})

    {:noreply, socket} = Index.handle_info({:new_node, "127.0.0.1:5", :connection_failed}, socket)
    assert socket.assigns.connect_error =~ "Could not connect to 127.0.0.1:5"
    assert socket.assigns.flash == %{}
  end

  test "this tab's node closes the form and opens in the dashboard; another node is announced" do
    socket = connecting_socket()

    {:noreply, socket} = Index.handle_info({:new_node, "10.9.9.9:1", %{}}, socket)
    assert socket.assigns.show_connect_modal
    assert socket.assigns.connecting == "127.0.0.1:5"
    assert socket.assigns.flash["info"] =~ "10.9.9.9:1"
    assert socket.redirected == nil
    assert Map.has_key?(socket.assigns.active_nodes, {~c"10.9.9.9", 1})

    socket = put_in(socket.assigns.flash, %{})
    {:noreply, socket} = Index.handle_info({:new_node, "127.0.0.1:5", %{}}, socket)
    refute socket.assigns.show_connect_modal
    assert socket.assigns.connecting == nil
    assert socket.assigns.connect_ref == nil
    assert socket.assigns.flash == %{}
    assert {:live, :patch, %{to: "/dashboard?node=127.0.0.1%3A5"}} = socket.redirected
    assert Map.has_key?(socket.assigns.active_nodes, {~c"127.0.0.1", 5})
  end

  test "only the timer of the current attempt ends it" do
    socket = connecting_socket()

    # an earlier attempt's timer, e.g. to the same address
    {:noreply, ^socket} = Index.handle_info({:connect_timeout, make_ref()}, socket)

    {:noreply, socket} =
      Index.handle_info({:connect_timeout, socket.assigns.connect_ref}, socket)

    assert socket.assigns.connecting == nil
    assert socket.assigns.connect_ref == nil
    assert socket.assigns.connect_error =~ "No answer from 127.0.0.1:5"
  end

  test "a timed-out connect with no form on screen is an error that stays" do
    socket = connecting_socket(%{show_connect_modal: false})

    {:noreply, socket} =
      Index.handle_info({:connect_timeout, socket.assigns.connect_ref}, socket)

    assert socket.assigns.connect_error == nil
    assert [error] = errors(socket)
    assert error =~ "No answer from 127.0.0.1:5"
  end

  test "closing the connect form drops the attempt" do
    socket = connecting_socket()
    ref = socket.assigns.connect_ref

    {:noreply, socket} = Index.handle_event("close_connect_modal", %{}, socket)
    assert socket.assigns.connecting == nil
    assert socket.assigns.connect_ref == nil

    # its timer then finds nothing to end
    {:noreply, socket} = Index.handle_info({:connect_timeout, ref}, socket)
    assert socket.assigns.connect_error == nil
    assert socket.assigns.flash == %{}
  end

  test "a scan says when no new node answered", %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    view |> element("#scan-btn") |> render_click()
    assert has_element?(view, "#scan-btn[disabled]", "Scan")

    # the end of the scan window, with the nodes known when it started
    known = :sys.get_state(view.pid).socket.assigns.scanning
    send(view.pid, {:scan_done, known})
    assert has_element?(view, "#flash-info", "No new nodes")
    refute has_element?(view, "#scan-btn[disabled]")
  end

  test "the pause switch says it stops recording, and the start time is a local time",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path)

    assert has_element?(view, "#live-updates-toggle", "Live & recording")
    assert has_element?(view, ~s(#live-updates-toggle[data-confirm*="recording stop"]))
    assert has_element?(view, ~s(time#node-started[datetime][phx-hook]))
  end

  test "a bool parameter is set by choosing true or false",
       %{conn: conn, node_id: node_id, path: path} do
    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(@desc_a)
      |> put_in([:modules, :temp, :accessibles, :heater], %{
        datainfo: %{type: "bool"},
        readonly: false,
        description: "heater on"
      })

    connect_node(node_id, raw, notify: self())
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    view = open_dashboard(conn, path <> "&module=temp")

    form = ~s(#inspector form[id^="set-form:"][id$=":temp:heater"])
    assert has_element?(view, form <> " select option[value=true]")

    view |> element(form) |> render_submit(%{"value" => "true"})
    assert_receive {:fake_request, ^node_id, {:change, "temp", "heater", "true"}}, 2_000
  end

  test "running a command reports how it ended and keeps the page alive",
       %{conn: conn, node_id: node_id, path: path} do
    raw =
      "eq-#{elem(node_id, 1)}"
      |> raw_description(@desc_a)
      |> put_in([:modules, :temp, :accessibles, :stop], %{
        datainfo: %{type: "command"},
        description: "stop"
      })

    connect_node(node_id, raw)
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    view = open_dashboard(conn, path)
    ref = Process.monitor(view.pid)

    form = ~s(form[id="cmd-form:module_dash:#{topic(node_id)}:temp:stop"])
    view |> element(form) |> render_submit()

    eventually(fn -> has_element?(view, "#flash-info", "temp:stop done") end)
    refute_received {:DOWN, ^ref, :process, _, _}

    FakeNodeStatem.set_reply(node_id, :do, fn {:do, module, command, _} ->
      {:error, :do, "#{module}:#{command}", "IsBusy", "still moving", %{}}
    end)

    view |> element(form) |> render_submit()

    eventually(fn -> has_element?(view, "#errors", "IsBusy still moving") end)
    refute_received {:DOWN, ^ref, :process, _, _}
  end

  # "127.0.0.1:1234" -> CSS-safe id selector part
  test "a stop and a resume of recording reach the open plot as gaps",
       %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=temp")
    [node] = SecantService.SecNodes.active_sec_nodes!()
    id = Index.plot_id(node, "temp", nil)

    send_value_update(node_id, "temp", "value", [3.75, %{t: 1_700_000_002.0}])
    session = {node_id, node.uuid}
    SecantService.PlotCache.recording(session, :stopped, 1_700_000_003_000, :disconnected)
    SecantService.PlotCache.recording(session, :resumed, 1_700_000_009_000)
    rerender(view)

    assert_push_event(view, "extend-chart-" <> ^id, %{seriesUpdates: [_ | _]})

    # not while the table is there instead
    view |> element(~s([id="#{id}-tab-table"])) |> render_click()
    batch = [{"temp", "value", [[3.0, %{t: System.os_time(:second)}]]}]
    send(view.pid, {:plot_data, session, batch})
    render(view)
    refute_push_event(view, "extend-chart-" <> id, _, 50)

    assert_push_event(view, "gap-chart-" <> ^id, %{
      kind: "open",
      ms: 1_700_000_003_000,
      reason: "disconnected"
    })

    assert_push_event(view, "gap-chart-" <> ^id, %{kind: "close", ms: 1_700_000_009_000} = close)
    refute Map.has_key?(close, :reason)
  end

  test "plot messages of the node before a switch do not reach the next node's plot",
       %{conn: conn, node_id: node_id, path: path} do
    other_id = unique_node_id()
    %{uuid: uuid} = connect_and_wait(node_id, @desc_a)
    connect_and_wait(other_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=temp")
    {:ok, other} = SecantService.NodeValues.get_node_db(other_id)
    id = Index.plot_id(other, "temp", nil)

    # what the first node sends is queued behind the switch
    :sys.suspend(view.pid)

    switch =
      Task.async(fn -> render_patch(view, "/dashboard?node=#{topic(other_id)}&module=temp") end)

    assert eventually(fn ->
             {:messages, queued} = Process.info(view.pid, :messages)
             Enum.any?(queued, &match?(%Phoenix.Socket.Message{}, &1))
           end)

    now = System.os_time(:second)
    send_value_update(node_id, "temp", "value", [3.75, %{t: now}])
    SecantService.PlotCache.recording({node_id, uuid}, :stopped, now * 1000, :disconnected)
    SecantService.PlotCache.flush(node_id)
    :sys.resume(view.pid)
    Task.await(switch)
    render_async(view)

    trend = SecantServiceWeb.DashboardComponents.sparkline_id(other, "temp")
    assert has_element?(view, ~s([id="#{trend}"]))
    %{proxy: {ref, _topic, _}} = view

    for event <- ["spark-add-" <> trend, "extend-chart-" <> id, "gap-chart-" <> id],
        do: refute_receive({^ref, {:push_event, ^event, _}}, 50)
  end

  test "a recording event leaves a plot without a graph (status, a table) alone",
       %{conn: conn, node_id: node_id, path: path} do
    %{uuid: uuid} = connect_and_wait(node_id, @desc_a)
    view = open_dashboard(conn, path <> "&module=temp")
    render_hook(view, "plot_parameter", %{"param" => "status"})
    render_async(view)

    SecantService.PlotCache.recording({node_id, uuid}, :stopped, 1_700_000_003_000)
    # the cache has published; the view handles it, then the component update
    SecantService.PlotCache.flush(node_id)
    rerender(view)

    assert render(view) =~ "temp"
  end

  describe "proxy modules" do
    # a node with the ordinary module `heater` and `proxy`, a proxy of
    # `cryo` on the node with the equipment id `origin_eq`
    defp connect_proxy(node_id, origin_eq, proxy \\ "cryo_p") do
      raw =
        "proxy-#{elem(node_id, 1)}"
        |> raw_description(%{proxy => ["value", "status"], "heater" => ["value"]})
        |> put_in([:modules, String.to_atom(proxy), :_origin], %{
          equipment_id: origin_eq,
          module: "cryo"
        })

      state = connect_node(node_id, raw)
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      state
    end

    defp connect_origin(origin_eq) do
      node_id = unique_node_id()
      state = connect_node(node_id, raw_description(origin_eq, %{"cryo" => ["value", "status"]}))
      assert_receive {:node_services_ready, ^node_id, _}, 5_000
      {node_id, state}
    end

    defp origin_link(node_id),
      do:
        ~s(#proxy-origin-link[href="/dashboard?node=#{URI.encode_www_form(topic(node_id))}&module=cryo"])

    setup %{node_id: node_id} do
      {:ok, origin_eq: "rack-#{elem(node_id, 1)}"}
    end

    test "proxy card is marked and a disconnected origin is named without a link",
         %{conn: conn, node_id: node_id, path: path} = ctx do
      connect_proxy(node_id, ctx.origin_eq)
      view = open_dashboard(conn, path <> "&module=cryo_p")

      assert has_element?(view, "#card-cryo_p #card-cryo_p-proxy")
      refute has_element?(view, "#card-heater-proxy")
      assert has_element?(view, "#inspector #proxy-badge")
      assert has_element?(view, "#proxy-origin", "cryo")
      assert has_element?(view, "#proxy-origin", ctx.origin_eq)
      assert has_element?(view, "#proxy-origin-disconnected")
      refute has_element?(view, "#proxy-origin-link")

      # an ordinary module names no origin
      render_patch(view, path <> "&module=heater")
      refute has_element?(view, "#proxy-origin")
      refute has_element?(view, "#proxy-badge")
    end

    test "the link follows the origin node connecting and disconnecting, and opens its module",
         %{conn: conn, node_id: node_id, path: path} = ctx do
      connect_proxy(node_id, ctx.origin_eq)
      view = open_dashboard(conn, path <> "&module=cryo_p")
      refute has_element?(view, "#proxy-origin-link")

      {origin_id, origin} = connect_origin(ctx.origin_eq)
      rerender(view)

      assert has_element?(view, origin_link(origin_id))
      refute has_element?(view, "#proxy-origin-disconnected")

      # the origin loses its connection: it stays in the node list
      lost = %{origin | state: :disconnected}
      broadcast("state_change", {:state_change, topic(origin_id), lost})
      rerender(view)

      refute has_element?(view, "#proxy-origin-link")
      assert has_element?(view, "#proxy-origin-disconnected")

      back = %{lost | state: :initialized}
      broadcast("state_change", {:state_change, topic(origin_id), back})
      rerender(view)

      view |> element("#proxy-origin-link") |> render_click()
      assert_patch(view, "/dashboard?node=#{URI.encode_www_form(topic(origin_id))}&module=cryo")
      render_async(view)

      assert has_element?(view, "#inspector #module-detail-cryo")
      assert has_element?(view, "#card-cryo")
      refute has_element?(view, "#proxy-origin")
    end

    test "the link opens the origin's module when its services are still starting",
         %{conn: conn, node_id: node_id, path: path} = ctx do
      connect_proxy(node_id, ctx.origin_eq)
      view = open_dashboard(conn, path <> "&module=cryo_p")

      # the origin is known to the page, its services are not up yet; its
      # first module is not the linked one
      origin_id = unique_node_id()
      raw = raw_description(ctx.origin_eq, %{"aaa" => ["value"], "cryo" => ["value", "status"]})
      seed_node_table(origin_id, raw)
      origin = node_state(origin_id, raw)
      start_supervised!({FakeNodeStatem, {origin_id, origin, []}})
      send(view.pid, {:new_node, topic(origin_id), origin})

      view |> element("#proxy-origin-link") |> render_click()
      refute has_element?(view, "#inspector")

      broadcast("new_node", {:new_node, topic(origin_id), origin})
      assert_receive {:node_services_ready, ^origin_id, _}, 5_000
      rerender(view)

      assert has_element?(view, "#inspector #module-detail-cryo")
    end

    test "an equipment id two connected nodes share gets no link",
         %{conn: conn, node_id: node_id, path: path} = ctx do
      connect_proxy(node_id, ctx.origin_eq)
      connect_origin(ctx.origin_eq)
      connect_origin(ctx.origin_eq)
      view = open_dashboard(conn, path <> "&module=cryo_p")

      assert has_element?(view, "#proxy-origin", ctx.origin_eq)
      refute has_element?(view, "#proxy-origin-link")
      refute has_element?(view, "#proxy-origin-disconnected")
    end
  end

  test "a live plot keeps its time range slider", %{conn: conn, node_id: node_id, path: path} do
    connect_and_wait(node_id, @desc_a)
    {:ok, view, _html} = live(conn, path <> "&module=temp")
    render_async(view, 5_000)
    assert has_element?(view, "[id^='rangeslider-btn-']")
  end

  describe "inspector quick command bar" do
    test "shows ordered command buttons between Plot and Parameters in live mode while keeping generic cards to standard commands",
         %{conn: conn, node_id: node_id, path: path} do
      raw =
        "eq-#{elem(node_id, 1)}"
        |> raw_description(@desc_a)
        |> update_in([:modules, :temp, :accessibles], fn acc ->
          Map.merge(acc, %{
            calibrate: %{
              datainfo: %{
                type: "command",
                argument: %{
                  type: "struct",
                  members: %{target: %{type: "double"}, note: %{type: "string"}},
                  optional: ["note"]
                }
              },
              description: "Calibrate sensor"
            },
            go: %{datainfo: %{type: "command"}, description: "Start control"},
            reset: %{datainfo: %{type: "command"}, description: "Reset controller"},
            stop: %{datainfo: %{type: "command"}, description: "Stop immediately"}
          })
        end)

      state = connect_node(node_id, raw)
      assert_receive {:node_services_ready, ^node_id, _}, 5_000

      view = open_dashboard(conn, path <> "&module=temp")
      html = render(view)

      # Quick command bar sits between Plot and Parameters, and full Commands stays below Parameters
      assert has_element?(view, "#inspector #quick-commands")
      {plot_pos, _} = :binary.match(html, ~s(aria-label="Plot"))
      {quick_pos, _} = :binary.match(html, ~s(id="quick-commands"))
      {params_pos, _} = :binary.match(html, ~s(aria-label="Parameters"))
      {cmds_pos, _} = :binary.match(html, ~s(aria-label="Commands"))
      assert plot_pos < quick_pos
      assert quick_pos < params_pos
      assert params_pos < cmds_pos

      # stop first, go second, then remaining commands with description tooltips
      quick_html = view |> element("#inspector #quick-commands") |> render()
      {stop_pos, _} = :binary.match(quick_html, "Stop\n")
      {go_pos, _} = :binary.match(quick_html, "Go\n")
      {cal_pos, _} = :binary.match(quick_html, "Calibrate…")
      {reset_pos, _} = :binary.match(quick_html, "Reset\n")
      assert stop_pos < go_pos
      assert go_pos < cal_pos
      assert go_pos < reset_pos
      assert quick_html =~ ~s(title="Calibrate sensor")
      assert quick_html =~ ~s(title="Stop immediately")

      # Generic module card keeps only stop and go and counts the 2 custom commands
      card_html = view |> element("#card-temp") |> render()
      assert card_html =~ "Stop"
      assert card_html =~ "Go"
      refute card_html =~ "Calibrate"
      refute card_html =~ "Reset"
      assert card_html =~ "2 commands"

      # A module with no commands renders no quick command bar
      render_patch(view, path <> "&module=press")
      render_async(view)
      refute has_element?(view, "#inspector #quick-commands")

      # Data browser (non-live history mode) renders no quick command bar
      {:ok, browse_view, _browse_html} =
        live(conn, "/browse/node/#{state.uuid}?module=temp")

      render_async(browse_view)
      refute has_element?(browse_view, "#quick-commands")
    end
  end

  describe "live value freshness" do
    test "shows freshness metadata, stale read-only values, non-stale target, and updates threshold on pollinterval change",
         %{conn: conn, node_id: node_id, path: path} do
      raw =
        "eq-#{elem(node_id, 1)}"
        |> raw_description(%{"temp" => ["value", "status", "target", "pollinterval"]})
        |> put_in([:modules, :temp, :accessibles, :pollinterval], %{
          datainfo: %{type: "double", unit: "s"},
          description: "poll interval",
          readonly: false
        })

      connect_node(node_id, raw)
      assert_receive {:node_services_ready, ^node_id, _}, 5_000

      view = open_dashboard(conn, path <> "&module=temp")
      node_str = topic(node_id)

      old_t = System.system_time(:second) - 120.0
      fresh_t = System.system_time(:second) - 1.0

      # Seed pollinterval = 2 s (threshold 20 s), old read-only value & status, and old writable target
      send_value_update(node_id, "temp", "pollinterval", [2.0, %{t: fresh_t}])
      send_value_update(node_id, "temp", "value", [25.5, %{t: old_t, e: 0.05}])
      send_value_update(node_id, "temp", "status", [[100, "ok"], %{t: old_t}])
      send_value_update(node_id, "temp", "target", [30.0, %{t: old_t}])

      hero_id = "#freshness\\:module_dash\\:#{escape(node_str)}\\:temp\\:value"
      target_id = "#freshness\\:module_dash\\:#{escape(node_str)}\\:temp\\:target"
      status_id = "#freshness\\:module_indicator_mod\\:#{escape(node_str)}\\:temp"

      eventually(fn ->
        has_element?(
          view,
          "#{hero_id}[data-readonly='true'][data-ts-ms='#{trunc(old_t * 1000)}'][data-threshold-ms='20000']"
        ) and
          has_element?(view, "#{status_id}[data-ts-ms]") and
          has_element?(view, target_id)
      end)

      # Hero exposes inline age and hidden dev details (including e)
      hero_html = view |> element(hero_id) |> render()
      assert hero_html =~ "data-freshness-age"
      assert hero_html =~ "sc-adv"
      assert hero_html =~ "± 0.05"

      # Status indicator is never marked stale, while hover still shows last update time
      status_html = view |> element(status_id) |> render()
      assert status_html =~ ~s(data-readonly="false")
      assert status_html =~ ~s(data-base-title="ok")

      # Writable target is never stale and stays layout-safe (no inline age)
      target_html = view |> element(target_id) |> render()
      assert target_html =~ ~s(data-readonly="false")
      refute target_html =~ "data-freshness-age"

      # Raising pollinterval to 30 s (threshold 300 s) reaches the value
      send_value_update(node_id, "temp", "pollinterval", [30.0, %{t: fresh_t}])

      eventually(fn ->
        has_element?(view, "#{hero_id}[data-threshold-ms='300000']")
      end)
    end
  end

  defp escape(id), do: String.replace(id, ~r/([.:])/, "\\\\\\1")

  test "the plot of a card leaves out a target that is for experts" do
    module = fn visibility -> %{parameters: [%{name: "target", visibility: visibility}]} end
    plotted = &SecantServiceWeb.DashboardComponents.plotted_target(module.(&1))

    assert %{name: "target"} = plotted.(nil)
    assert plotted.("expert") == nil
    assert SecantServiceWeb.DashboardComponents.plotted_target(%{parameters: []}) == nil
  end
end
