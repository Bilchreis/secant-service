defmodule SecantServiceWeb.SystemHistoryLiveTest do
  @moduledoc """
  The historical view of a SECoP system: the state at a chosen time, the
  timeline with its gaps, scrubbing with slow and failing reads, playback,
  and the time in the address.
  """
  use SecantServiceWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.PowerSupply

  @status_info %{
    "type" => "tuple",
    "members" => [
      %{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}},
      %{"type" => "string"}
    ]
  }

  setup do
    put_env(:systems, [PowerSupply])
    # ticks only when a test sends one
    put_env(:system_view_tick_ms, 3_600_000)
    :ok
  end

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)
  defp ms(iso), do: DateTime.to_unix(at(iso), :millisecond)

  # A recorded session of the power supply `mag5t_x`, recorded 08:00–12:00
  # and 13:00–17:00, with `current.value` readings every hour from 08:00 and
  # `current.target` 2.0 at 10:00 and 3.0 at 10:05.
  defp session(opts \\ []) do
    systems = %{
      "mag5t_x" => %{
        "system" => "PowerSupply:0",
        "modules" => %{"current" => "magcur_x", "voltage" => "magvolt_x"}
      },
      "old_ps" => %{"system" => "PowerSupply:1", "modules" => %{"current" => "magcur_x"}}
    }

    node = generate(sec_node(custom_properties: %{"systems" => systems}))

    cur =
      generate(
        sec_module(sec_node_id: node.uuid, name: "magcur_x", interface_classes: ["Readable"])
      )

    volt =
      generate(
        sec_module(sec_node_id: node.uuid, name: "magvolt_x", interface_classes: ["Readable"])
      )

    value = generate(parameter(name: "value", module_id: cur.id))
    target = generate(parameter(name: "target", module_id: cur.id, readonly: false))
    status = generate(parameter(name: "status", module_id: cur.id, datainfo: @status_info))
    _voltage = generate(parameter(name: "value", module_id: volt.id))

    params = %{value: value, target: target, status: status}
    extra = for {p, v, t} <- Keyword.get(opts, :extra, []), do: {Map.fetch!(params, p), v, t}

    readings =
      [{target, 2.0, "2026-03-02T10:00:00Z"}, {target, 3.0, "2026-03-02T10:05:00Z"}] ++
        [{status, [100, "idle"], "2026-03-02T08:00:00Z"}] ++
        for(h <- 8..16, h != 12, do: {value, h * 1.0, "2026-03-02T#{pad(h)}:00:00Z"}) ++ extra

    rows = for {p, v, t} <- readings, do: Storage.to_row(v, p, at(t), %{})
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    for {from, to} <- Keyword.get(opts, :spans, [{"08", "12"}, {"13", "17"}]) do
      record_span!(node, at("2026-03-02T#{from}:00:00Z"), at("2026-03-02T#{to}:00:00Z"))
    end

    node
  end

  # one playback tick, as the page's timer sends it
  defp tick(view) do
    %{playing: %{token: token}} = :sys.get_state(view.pid).socket.assigns
    send(view.pid, {:tick, token})
  end

  defp pad(h), do: h |> Integer.to_string() |> String.pad_leading(2, "0")

  defp history_path(node, []), do: "/browse/node/#{node.uuid}/systems/mag5t_x"
  defp history_path(node, query), do: history_path(node, []) <> "?" <> URI.encode_query(query)

  defp open(node, query \\ []) do
    {:ok, view, _html} = live(build_conn(), history_path(node, query))
    render_async(view, 2_000)
    view
  end

  defp shown(view),
    do:
      view
      |> element("#history-at")
      |> render()
      |> then(&Regex.run(~r/datetime="([^"]+)"/, &1))
      |> List.last()

  defp wait_shown(view, iso) do
    SecantService.NodeFixtures.eventually(fn -> shown(view) == DateTime.to_iso8601(at(iso)) end)
  end

  describe "a view with pages" do
    alias SecantServiceWeb.TestSystems.PowerSupplyPages

    setup do
      put_env(:systems, [PowerSupplyPages])
      :ok
    end

    defp page?(view, key), do: has_element?(view, "#view-page-#{key}:not([hidden])")

    test "keeps the page over scrubbing, and the time and interval over a switch" do
      node = session()
      from = "2026-03-02T09:00:00.000Z"
      to = "2026-03-02T11:00:00.000Z"
      view = open(node, page: "current", from: from, to: to)
      assert page?(view, "current")
      assert has_element?(view, "#history-controls header #view-tab-current[aria-current=page]")

      render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T10:02:00Z")})
      at = "2026-03-02T10:02:00.000Z"
      assert_patch(view, history_path(node, at: at, from: from, to: to, page: "current"))
      render_async(view, 2_000)

      view |> element("#view-tab-voltage") |> render_click()
      assert_patch(view, history_path(node, at: at, from: from, to: to, page: "voltage"))
      assert page?(view, "voltage")
      assert shown(view) == at
      view |> element("#view-tab-overview") |> render_click()
      assert_patch(view, history_path(node, at: at, from: from, to: to))
    end

    test "a switch during playback does not set it back" do
      node = session()
      view = open(node, at: "2026-03-02T10:00:00.000Z")
      render_click(view, "play")
      playing = :sys.get_state(view.pid).socket.assigns.playing
      view |> element("#view-tab-current") |> render_click()
      assert page?(view, "current")
      assert %{playing: ^playing, wanted: wanted} = :sys.get_state(view.pid).socket.assigns
      assert wanted == ms("2026-03-02T10:00:00Z")

      render_click(view, "pause")
      assert_patch(view, history_path(node, at: "2026-03-02T10:00:00.000Z", page: "current"))
    end

    test "back after a pause leads to the time at which the tab was chosen" do
      node = session()
      view = open(node, at: "2026-03-02T10:00:00.000Z")
      render_click(view, "play")
      view |> element("#view-tab-current") |> render_click()
      # the entry that back returns to
      chosen = history_path(node, at: "2026-03-02T10:00:00.000Z", page: "current")
      assert_patch(view, chosen)

      # from here on the entry of the next tab changes
      view |> element("#view-tab-voltage") |> render_click()
      render_click(view, "pause")
      render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T10:02:00Z")})
      wait_shown(view, "2026-03-02T10:02:00.000Z")
      assert page?(view, "voltage")

      render_patch(view, chosen)
      wait_shown(view, "2026-03-02T10:00:00.000Z")
      assert page?(view, "current")
    end

    test "back to an address without a time shows the end again, as opening it does" do
      node = session()
      view = open(node)
      stop = shown(view)
      view |> element("#view-tab-current") |> render_click()
      render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T10:00:00Z")})
      wait_shown(view, "2026-03-02T10:00:00.000Z")

      render_patch(view, history_path(node, []))
      wait_shown(view, stop)
      assert page?(view, "overview")
    end

    test "the marks are those of the time shown" do
      node = session(extra: [{:status, [400, "quench"], "2026-03-02T15:00:00Z"}])
      view = open(node)
      assert has_element?(view, "#view-tab-current [data-fault=error]")
      render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T10:00:00Z")})
      render_async(view, 2_000)
      wait_shown(view, "2026-03-02T10:00:00.000Z")
      refute has_element?(view, "[data-fault]")
    end

    test "a load of the definitions keeps the page" do
      node = session()
      view = open(node, page: "current")
      send(view.pid, {:system_definitions, 1})
      {to, _flash} = assert_redirect(view, 1_000)
      assert to =~ "page=current"
    end
  end

  describe "opening" do
    test "a recorded session shows the view read-only, at its end" do
      node = session()
      view = open(node)

      assert has_element?(view, "#history-body #sv-body")
      assert has_element?(view, "#history-controls[phx-hook=ViewBars] #view-scale-fit")
      assert has_element?(view, "#history-controls #view-fullscreen")
      assert has_element?(view, "#sv-current", "16.0")
      # the session has a voltage module but no power one
      assert has_element?(view, "#sv-voltage-part")
      refute has_element?(view, "#sv-power-part")
      assert has_element?(view, "#history-body input[name=value][disabled]")
      assert shown(view) == "2026-03-02T17:00:00.000Z"
      assert has_element?(view, ~s(#history-timeline[data-start="#{ms("2026-03-02T08:00:00Z")}"]))

      assert has_element?(
               view,
               ~s(#history-timeline[data-gaps="[[#{ms("2026-03-02T12:00:00Z")},#{ms("2026-03-02T13:00:00Z")}]]"])
             )
    end

    test "an unknown session, an undeclared system and one without a view" do
      node = session()

      for p <- [
            "/browse/node/#{Ecto.UUID.generate()}/systems/mag5t_x",
            "/browse/node/#{node.uuid}/systems/nope",
            "/browse/node/#{node.uuid}/systems/old_ps"
          ] do
        {:ok, view, _html} = live(build_conn(), p)
        assert has_element?(view, "#system-unavailable"), p

        # no timeline: timeline events, however sent, change nothing
        render_click(view, "scrub", %{"at" => 1})
        render_click(view, "scrub_end", %{"at" => 1})
        render_click(view, "play", %{})
        assert has_element?(view, "#system-unavailable"), p
      end
    end

    test "links to the live view while the node is connected, following its state" do
      node = session()
      view = open(node)
      address = "#{node.host}:#{node.port}"

      # no client of the node runs in the test
      refute has_element?(view, "#open-live")

      send(view.pid, {:state_change, address, %{state: :initialized}})

      assert has_element?(
               view,
               ~s(#open-live[href="/systems/#{URI.encode_www_form(address)}/mag5t_x"])
             )

      # it opens on the page of the view that is on screen
      render_patch(view, history_path(node, page: "x"))
      assert has_element?(view, ~s(#open-live[href$="/mag5t_x?page=x"]))

      # another node's state changes nothing
      send(view.pid, {:state_change, "elsewhere:1", %{state: :disconnected}})
      assert has_element?(view, "#open-live")

      send(view.pid, {:state_change, address, %{state: :disconnected}})
      refute has_element?(view, "#open-live")

      # its client process was started again, and is in a handshake
      send(view.pid, {:state_change, address, %{state: :initialized}})
      restarted = {:new_node, address, %{state: :connected}}
      Phoenix.PubSub.broadcast(:secant_client_pubsub, "new_node", restarted)
      refute has_element?(view, "#open-live")
    end

    @tag :capture_log
    test "a recording that cannot be read says so, not that the session is gone" do
      node = session()
      put_env(:system_view_spans_reader, fn _uuid -> {:error, :timeout} end)

      {:ok, view, _html} = live(build_conn(), history_path(node, []))
      assert has_element?(view, "#system-unavailable", "The recording could not be read")
      refute has_element?(view, "#history-timeline")

      render_click(view, "scrub", %{"at" => 1})
      assert has_element?(view, "#system-unavailable", "The recording could not be read")
    end

    test "a node clock ahead: the timeline reaches its newest reading" do
      node = session(extra: [{:value, 99.0, "2026-03-02T17:05:00Z"}])
      view = open(node)
      assert shown(view) == "2026-03-02T17:05:00.000Z"
      assert has_element?(view, "#sv-current", "99.0")
      refute has_element?(view, "#history-not-recorded")
    end

    test "a time inside a gap shows the readings before it, marked" do
      node = session()
      view = open(node, at: "2026-03-02T12:30:00Z")
      wait_shown(view, "2026-03-02T12:30:00.000Z")
      assert has_element?(view, "#sv-current", "11.0")
      assert has_element?(view, "#history-not-recorded")
    end
  end

  describe "plots" do
    test "a plot starts at the shown time and is told each new one" do
      node = session()
      view = open(node)
      plot = ~s([data-sv-cursor] [id^="svplot-#{node.uuid}-"])

      assert has_element?(view, ~s([data-sv-cursor="#{ms("2026-03-02T17:00:00Z")}"]))
      assert has_element?(view, plot)

      t = ms("2026-03-02T10:03:00Z")
      render_hook(view, "scrub", %{"at" => t})
      assert_push_event(view, "sv-cursor", %{at: ^t}, 2_000)
      assert has_element?(view, ~s([data-sv-cursor="#{t}"]))
    end
  end

  describe "trends" do
    test "a trend shows the ten minutes before the shown time and follows it" do
      node = session()
      view = open(node)
      id = Widgets.sparkline_id(node.uuid, "current")
      assert has_element?(view, ~s(##{id}[phx-hook="Sparkline"]))

      view |> with_target("#" <> id) |> render_hook("spark-ready", %{})
      render_async(view, 2_000)
      stop = ms("2026-03-02T17:00:00Z")
      assert_push_event(view, "spark-init-" <> ^id, %{end: ^stop}, 2_000)

      # 10:06: the reading of 10:00 and both targets lie in the ten minutes
      move = fn iso ->
        t = ms(iso)
        render_hook(view, "scrub", %{"at" => t})
        assert_push_event(view, "sv-cursor", %{at: ^t}, 2_000)
        render_async(view, 2_000)
        t
      end

      t = move.("2026-03-02T10:06:00Z")
      assert_push_event(view, "spark-init-" <> ^id, %{end: ^t} = history, 2_000)
      assert history["value"] == [[ms("2026-03-02T10:00:00Z"), 10.0]]

      assert history["target"] == [
               [ms("2026-03-02T10:00:00Z"), 2.0],
               [ms("2026-03-02T10:05:00Z"), 3.0]
             ]

      # only the target is drawn from before the ten minutes on
      assert history.held == ["target"]

      # it came with more than the ten minutes, for the browser to move along
      assert history.from < ms("2026-03-02T09:56:00Z")
      assert history.to > ms("2026-03-02T10:10:00Z")
      move.("2026-03-02T10:10:00Z")
      init = "spark-init-" <> id
      %{proxy: {ref, _topic, _}} = view
      refute_receive {^ref, {:push_event, ^init, _}}

      # beyond that: the target of 10:05 is still in force where it starts
      t = move.("2026-03-02T10:30:00Z")
      assert_push_event(view, "spark-init-" <> ^id, %{end: ^t, from: from} = history, 2_000)
      assert history["value"] == []
      assert history["target"] == [[from, 3.0]]

      # the trend of a parameter other than the value starts with the
      # reading in force, as a setting is recorded only when it changes
      id_target = Widgets.sparkline_id(node.uuid, "current", "target")
      view |> with_target("#" <> id_target) |> render_hook("spark-ready", %{})
      render_async(view, 2_000)
      assert_push_event(view, "spark-init-" <> ^id_target, %{end: ^t} = of_target, 2_000)
      assert of_target["value"] == [[from, 3.0]]
      assert of_target.held == ["value"]
      refute Map.has_key?(of_target, "target")

      # a recorded trend takes no live readings
      send(
        view.pid,
        {:plot_data, {{~c"127.0.0.1", 1}, node.uuid}, [{"magcur_x", "value", [[2.0, %{t: 1.0}]]}]}
      )

      render(view)
      add = "spark-add-" <> id
      refute_receive {^ref, {:push_event, ^add, _}}
    end
  end

  describe "trends that cannot be loaded" do
    @tag :capture_log
    test "the page stays, and the next time asks again" do
      node = session()
      view = open(node)
      id = Widgets.sparkline_id(node.uuid, "current")

      # a parameter that cannot be read fails the load of all
      send(view.pid, {:sv_trend, id, [%{id: "none", held: false}]})
      render_async(view, 2_000)
      assert has_element?(view, "##{id}")

      view |> with_target("#" <> id) |> render_hook("spark-ready", %{})
      render_async(view, 2_000)
      assert_push_event(view, "spark-init-" <> ^id, %{end: _}, 2_000)
    end
  end

  describe "a load that fails while the charts have moved on" do
    test "a trend is cleared, and loaded again at the next time" do
      node = session()
      view = open(node)
      id = Widgets.sparkline_id(node.uuid, "current")
      view |> with_target("#" <> id) |> render_hook("spark-ready", %{})
      render_async(view, 2_000)
      assert_push_event(view, "spark-init-" <> ^id, %{end: _}, 2_000)

      Phoenix.LiveView.send_update(view.pid, SecantServiceWeb.Components.Sparkline,
        id: id,
        stretch: nil
      )

      stop = ms("2026-03-02T17:00:00Z")

      cleared = %{
        "value" => [],
        "target" => [],
        from: stop - 600_000,
        to: stop,
        end: stop,
        held: []
      }

      assert_push_event(view, "spark-init-" <> ^id, ^cleared, 2_000)

      t = ms("2026-03-02T16:59:00Z")
      render_hook(view, "scrub", %{"at" => t})
      assert_push_event(view, "spark-init-" <> ^id, %{end: ^t}, 2_000)
    end

    test "before the browser is ready, a trend of an earlier time is not kept for it" do
      node = session()
      view = open(node)
      id = Widgets.sparkline_id(node.uuid, "current")

      Phoenix.LiveView.send_update(view.pid, SecantServiceWeb.Components.Sparkline,
        id: id,
        stretch: nil
      )

      # asked for again, and not sent as it was loaded first
      view |> with_target("#" <> id) |> render_hook("spark-ready", %{})

      assert %{trends: %{wants: wants, loading: loading}} =
               :sys.get_state(view.pid).socket.assigns

      assert is_map_key(wants, id) or is_map_key(loading || %{}, id)
      stop = ms("2026-03-02T17:00:00Z")
      assert_push_event(view, "spark-init-" <> ^id, %{end: ^stop}, 2_000)
    end

    @tag :capture_log
    test "the charts return to the state shown" do
      view = open(session())
      put_env(:system_view_history_reader, fn _ids, _at -> exit(:no_database) end)
      render_hook(view, "scrub", %{"at" => ms("2026-03-02T10:00:00Z")})
      stop = ms("2026-03-02T17:00:00Z")
      assert_push_event(view, "sv-cursor", %{at: ^stop}, 2_000)
    end
  end

  describe "scrubbing" do
    defp gated_reader(test_pid) do
      fn ids, at ->
        send(test_pid, {:read_started, self(), at})

        receive do
          :release -> SecNodes.latest_readings(ids, at: at)
        end
      end
    end

    test "a fast drag with slow reads shows intermediate states and ends at the release" do
      node = session()
      view = open(node)
      put_env(:system_view_history_reader, gated_reader(self()))

      [t0, t1, t2, t3, t4, t5] =
        for h <- [9, 10, 11, 13, 14, 15], do: ms("2026-03-02T#{pad(h)}:00:00Z")

      render_hook(view, "scrub", %{"at" => t0})
      assert_receive {:read_started, r1, at1}, 2_000
      assert at1 == History.end_of_ms(t0)

      # t1 and t2 are superseded by t3 while r1 is still running
      render_hook(view, "scrub", %{"at" => t1})
      render_hook(view, "scrub", %{"at" => t2})
      render_hook(view, "scrub", %{"at" => t3})

      send(r1, :release)
      assert_receive {:read_started, r2, at2}, 2_000
      assert at2 == History.end_of_ms(t3)

      # t4 is superseded by scrub_end at t5 while r2 is running
      render_hook(view, "scrub", %{"at" => t4})
      render_hook(view, "scrub_end", %{"at" => t5})

      send(r2, :release)
      assert_receive {:read_started, r3, at3}, 2_000
      assert at3 == History.end_of_ms(t5)

      send(r3, :release)
      wait_shown(view, "2026-03-02T15:00:00.000Z")
      assert has_element?(view, "#sv-current", "15.0")
      refute_receive {:read_started, _, _}
    end

    test "a failing read is not retried, and a newer request is still read" do
      node = session()
      view = open(node)
      test_pid = self()
      fail_at = ms("2026-03-02T09:00:00Z")

      put_env(:system_view_history_reader, fn ids, at ->
        send(test_pid, {:read_started, self(), at})

        receive do
          :release ->
            if div(DateTime.to_unix(at, :millisecond), 1000) == div(fail_at, 1000) do
              raise "database down"
            end

            SecNodes.latest_readings(ids, at: at)
        end
      end)

      ExUnit.CaptureLog.capture_log(fn ->
        render_hook(view, "scrub", %{"at" => fail_at})
        assert_receive {:read_started, r1, _}, 2_000
        # lands while the failing read runs
        render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T14:00:00Z")})
        send(r1, :release)

        assert_receive {:read_started, r2, _}, 2_000
        send(r2, :release)
        wait_shown(view, "2026-03-02T14:00:00.000Z")
      end)

      ExUnit.CaptureLog.capture_log(fn ->
        render_hook(view, "scrub", %{"at" => fail_at})
        assert_receive {:read_started, r3, _}, 2_000
        ref = Process.monitor(r3)
        send(r3, :release)
        assert_receive {:DOWN, ^ref, :process, ^r3, _}, 2_000
        _ = :sys.get_state(view.pid)
      end)

      refute_receive {:read_started, _, _}

      # the next scrub reads again
      render_hook(view, "scrub", %{"at" => ms("2026-03-02T10:00:00Z")})
      assert_receive {:read_started, r4, _}, 2_000
      send(r4, :release)
      wait_shown(view, "2026-03-02T10:00:00.000Z")
    end

    test "the time stopped at goes into the address, and opening it shows that moment" do
      node = session()
      view = open(node)
      render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T10:03:12Z")})
      wait_shown(view, "2026-03-02T10:03:12.000Z")

      assert_patch(view, history_path(node, at: "2026-03-02T10:03:12.000Z"))
      fresh = open(node, at: "2026-03-02T10:03:12.000Z")
      wait_shown(fresh, "2026-03-02T10:03:12.000Z")
      assert has_element?(fresh, "#sv-current", "10.0")
    end

    test "a definitions load keeps the time" do
      node = session()
      view = open(node, at: "2026-03-02T10:03:00Z")
      wait_shown(view, "2026-03-02T10:03:00.000Z")

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        SecantService.Topics.system_definitions(),
        {:system_definitions, 2}
      )

      {to, _flash} = assert_redirect(view, 1_000)
      assert to =~ "at=2026-03-02T10%3A03%3A00.000Z"
    end
  end

  describe "playback" do
    defp clock(start \\ 0) do
      agent = start_supervised!({Agent, fn -> start end})
      put_env(:system_view_clock, fn -> Agent.get(agent, & &1) end)
      agent
    end

    defp advance_clock(agent, ms), do: Agent.update(agent, &(&1 + ms))

    test "at 60× ten seconds play ten minutes" do
      agent = clock()
      node = session()
      view = open(node, at: "2026-03-02T10:00:00Z")
      wait_shown(view, "2026-03-02T10:00:00.000Z")

      view |> element("#history-play") |> render_click()
      advance_clock(agent, 10_000)
      tick(view)
      wait_shown(view, "2026-03-02T10:10:00.000Z")
      assert has_element?(view, "#history-pause")
    end

    test "playback jumps over gaps, also two in one step, and never moves back" do
      agent = clock()
      node = session(spans: [{"08", "10"}, {"11", "12"}, {"13", "17"}])
      view = open(node, at: "2026-03-02T09:59:00Z")
      wait_shown(view, "2026-03-02T09:59:00.000Z")

      put_env(:system_view_history_reader, gated_reader(self()))
      view |> element("#history-speed-600") |> render_click()
      view |> element("#history-play") |> render_click()
      assert_receive {:read_started, r_play, _}, 2_000
      send(r_play, :release)

      # 62 min of recorded time: 1 min to the first gap (10–11), the whole
      # second span (11–12), the second gap (12–13), then 1 min of the third
      advance_clock(agent, div(62 * 60_000, 600))
      tick(view)
      assert_receive {:read_started, r0, _}, 2_000
      send(r0, :release)
      wait_shown(view, "2026-03-02T13:01:00.000Z")

      shown_before = ms("2026-03-02T13:01:00Z")

      # three more minutes of recorded time, two ticks arriving while the first reads
      advance_clock(agent, 100)
      tick(view)
      assert_receive {:read_started, r1, at1}, 2_000
      advance_clock(agent, 100)
      tick(view)
      advance_clock(agent, 100)
      tick(view)
      send(r1, :release)

      assert_receive {:read_started, r2, at2}, 2_000
      send(r2, :release)
      wait_shown(view, "2026-03-02T13:04:00.000Z")

      after_gaps = Enum.map([at1, at2], &DateTime.to_unix(&1, :millisecond))
      assert Enum.all?(after_gaps, &(&1 > shown_before))
      assert after_gaps == Enum.sort(after_gaps)
    end

    test "pausing and playing again runs one chain of ticks" do
      agent = clock()
      node = session()
      view = open(node, at: "2026-03-02T09:00:00Z")
      wait_shown(view, "2026-03-02T09:00:00.000Z")
      start = ms("2026-03-02T09:00:00Z")
      wanted = fn -> :sys.get_state(view.pid).socket.assigns.wanted end

      view |> element("#history-play") |> render_click()
      %{playing: %{token: old}} = :sys.get_state(view.pid).socket.assigns
      render_click(view, "pause", %{})
      view |> element("#history-play") |> render_click()
      %{playing: %{token: new}} = :sys.get_state(view.pid).socket.assigns
      assert old != new

      advance_clock(agent, 1_000)

      # the first play's tick, still on its way: ignored
      send(view.pid, {:tick, old})
      assert wanted.() == start

      # the current play's tick moves on
      tick(view)
      assert wanted.() > start
    end

    test "tabs lead to the time on screen while playing, not to one still being read" do
      put_env(:systems, [SecantServiceWeb.TestSystems.PowerSupplyPages])
      agent = clock()
      node = session()
      view = open(node, at: "2026-03-02T09:00:00Z")
      wait_shown(view, "2026-03-02T09:00:00.000Z")
      put_env(:system_view_history_reader, gated_reader(self()))
      view |> element("#history-play") |> render_click()
      advance_clock(agent, 30_000)
      tick(view)
      assert_receive {:read_started, reader, _}, 2_000

      to = history_path(node, at: "2026-03-02T09:00:00.000Z", page: "current")
      assert has_element?(view, "#view-tab-current[href='#{to}']")
      send(reader, :release)
      # that was the read at the start of playback; now that of the tick
      assert_receive {:read_started, reader, _}, 2_000
      send(reader, :release)
      wait_shown(view, "2026-03-02T09:30:00.000Z")
      assert has_element?(view, "#view-tab-current[href*='09%3A30%3A00']")
    end

    test "slow reads while playing still move the view forward" do
      agent = clock()
      node = session()
      view = open(node, at: "2026-03-02T09:00:00Z")
      wait_shown(view, "2026-03-02T09:00:00.000Z")
      put_env(:system_view_history_reader, gated_reader(self()))

      view |> element("#history-play") |> render_click()

      # tick 1 starts a read; ticks 2–3 arrive while it runs
      advance_clock(agent, 30_000)
      tick(view)
      assert_receive {:read_started, r1, _}, 2_000
      advance_clock(agent, 30_000)
      tick(view)
      advance_clock(agent, 30_000)
      tick(view)
      send(r1, :release)

      # ticks 4–5 arrive while the coalesced read runs
      assert_receive {:read_started, r2, _}, 2_000
      advance_clock(agent, 30_000)
      tick(view)
      advance_clock(agent, 30_000)
      tick(view)
      send(r2, :release)

      assert_receive {:read_started, r3, _}, 2_000
      send(r3, :release)

      # 150 s at 60× is 2.5 h: the view moved on, and ends there
      wait_shown(view, "2026-03-02T11:30:00.000Z")
    end

    test "playback stops at the end of the timeline" do
      agent = clock()
      node = session()
      view = open(node, at: "2026-03-02T16:30:00Z")
      wait_shown(view, "2026-03-02T16:30:00.000Z")

      view |> element("#history-play") |> render_click()
      advance_clock(agent, 3_600_000)
      tick(view)

      wait_shown(view, "2026-03-02T17:00:00.000Z")
      assert has_element?(view, "#history-play")
      assert_patch(view, history_path(node, at: "2026-03-02T17:00:00.000Z"))
    end
  end

  describe "the session interval" do
    defp data(view, selector, name) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("data-" <> name)
      |> List.first()
    end

    defp iso_ms(iso),
      do: iso |> ms() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

    defp assigned(view, key), do: Map.fetch!(:sys.get_state(view.pid).socket.assigns, key)

    test "the detail track spans the interval, the session bar the whole session" do
      node = session()
      view = open(node, from: "2026-03-02T11:30:00Z", to: "2026-03-02T12:30:00Z")

      assert data(view, "#history-timeline", "start") == to_string(ms("2026-03-02T11:30:00Z"))
      assert data(view, "#history-timeline", "end") == to_string(ms("2026-03-02T12:30:00Z"))

      assert data(view, "#history-timeline", "gaps") ==
               Jason.encode!([[ms("2026-03-02T12:00:00Z"), ms("2026-03-02T12:30:00Z")]])

      assert data(view, "#history-interval", "start") == to_string(ms("2026-03-02T08:00:00Z"))
      assert data(view, "#history-interval", "end") == to_string(ms("2026-03-02T17:00:00Z"))
      assert data(view, "#history-interval", "from") == to_string(ms("2026-03-02T11:30:00Z"))

      # an interval without a time: the cursor at its end
      wait_shown(view, "2026-03-02T12:30:00.000Z")
    end

    test "without an interval the detail track spans the whole session" do
      view = open(session())
      assert data(view, "#history-timeline", "start") == to_string(ms("2026-03-02T08:00:00Z"))
      assert data(view, "#history-timeline", "end") == to_string(ms("2026-03-02T17:00:00Z"))
      wait_shown(view, "2026-03-02T17:00:00.000Z")
    end

    test "a 20-minute interval of a long session gives a 20-minute detail track" do
      view = open(session(), from: "2026-03-02T10:00:00Z", to: "2026-03-02T10:20:00Z")
      start = String.to_integer(data(view, "#history-timeline", "start"))
      stop = String.to_integer(data(view, "#history-timeline", "end"))
      # keyboard steps are 1/200 of the track (assets/js/system_timeline.mjs): 6 s
      assert div(stop - start, 200) == 6_000
    end

    test "a time outside the interval is put at its nearest end" do
      view =
        open(session(),
          from: "2026-03-02T10:00:00Z",
          to: "2026-03-02T10:20:00Z",
          at: "2026-03-02T10:30:00Z"
        )

      wait_shown(view, "2026-03-02T10:20:00.000Z")

      # scrubbing stays inside it too
      render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T09:00:00Z")})
      wait_shown(view, "2026-03-02T10:00:00.000Z")
    end

    test "brushing away from the cursor brings it along, and the address follows" do
      node = session()
      view = open(node, at: "2026-03-02T10:05:00Z")
      wait_shown(view, "2026-03-02T10:05:00.000Z")

      from = ms("2026-03-02T11:00:00Z")
      to = ms("2026-03-02T11:10:00Z")
      render_hook(view, "interval", %{"from" => from, "to" => to})
      wait_shown(view, "2026-03-02T11:00:00.000Z")
      assert has_element?(view, "#sv-current", "11.0")
      assert data(view, "#history-timeline", "start") == to_string(from)

      render_hook(view, "interval_end", %{"from" => from, "to" => to})

      assert_patch(
        view,
        history_path(node,
          at: iso_ms("2026-03-02T11:00:00Z"),
          from: iso_ms("2026-03-02T11:00:00Z"),
          to: iso_ms("2026-03-02T11:10:00Z")
        )
      )
    end

    test "a new interval that holds the cursor leaves it where it is" do
      node = session()
      view = open(node, at: "2026-03-02T10:05:00Z")
      wait_shown(view, "2026-03-02T10:05:00.000Z")

      render_hook(view, "interval_end", %{
        "from" => ms("2026-03-02T09:35:00Z"),
        "to" => ms("2026-03-02T10:35:00Z")
      })

      assert_patch(
        view,
        history_path(node,
          at: iso_ms("2026-03-02T10:05:00Z"),
          from: iso_ms("2026-03-02T09:35:00Z"),
          to: iso_ms("2026-03-02T10:35:00Z")
        )
      )

      assert assigned(view, :wanted) == ms("2026-03-02T10:05:00Z")
    end

    test "the whole session as an interval leaves the address without one" do
      node = session()
      view = open(node, from: "2026-03-02T10:00:00Z", to: "2026-03-02T10:20:00Z")
      wait_shown(view, "2026-03-02T10:20:00.000Z")

      render_hook(view, "interval_end", %{
        "from" => ms("2026-03-02T08:00:00Z"),
        "to" => ms("2026-03-02T17:00:00Z")
      })

      assert_patch(view, history_path(node, at: iso_ms("2026-03-02T10:20:00Z")))
      assert assigned(view, :interval) == nil
    end

    test "playing from the interval's end plays on from the cursor" do
      _agent = clock()
      view = open(session(), from: "2026-03-02T10:00:00Z", to: "2026-03-02T10:20:00Z")
      wait_shown(view, "2026-03-02T10:20:00.000Z")

      view |> element("#history-play") |> render_click()
      assert %{at0: at0} = assigned(view, :playing)
      assert at0 == ms("2026-03-02T10:20:00Z")
    end

    test "playing past the interval moves it on, keeping its width" do
      agent = clock()
      node = session()

      view =
        open(node,
          from: "2026-03-02T10:00:00Z",
          to: "2026-03-02T10:20:00Z",
          at: "2026-03-02T10:15:00Z"
        )

      wait_shown(view, "2026-03-02T10:15:00.000Z")

      # 60×: 6 s play 6 min, to 10:21
      view |> element("#history-play") |> render_click()
      advance_clock(agent, 6_000)
      tick(view)
      wait_shown(view, "2026-03-02T10:21:00.000Z")

      assert assigned(view, :interval) == {ms("2026-03-02T10:21:00Z"), ms("2026-03-02T10:41:00Z")}
      assert data(view, "#history-timeline", "start") == to_string(ms("2026-03-02T10:21:00Z"))

      # pausing puts the moved interval into the address
      render_click(view, "pause", %{})

      assert_patch(
        view,
        history_path(node,
          at: iso_ms("2026-03-02T10:21:00Z"),
          from: iso_ms("2026-03-02T10:21:00Z"),
          to: iso_ms("2026-03-02T10:41:00Z")
        )
      )
    end

    test "playing over a gap past the interval starts it where the cursor lands" do
      agent = clock()

      view =
        open(session(),
          from: "2026-03-02T11:50:00Z",
          to: "2026-03-02T12:00:00Z",
          at: "2026-03-02T11:55:00Z"
        )

      wait_shown(view, "2026-03-02T11:55:00.000Z")
      view |> element("#history-speed-600") |> render_click()
      view |> element("#history-play") |> render_click()

      # 600×: 1 s plays 10 min of recorded time, 5 before the gap 12–13, 5 after
      advance_clock(agent, 1_000)
      tick(view)
      wait_shown(view, "2026-03-02T13:05:00.000Z")
      assert assigned(view, :interval) == {ms("2026-03-02T13:05:00Z"), ms("2026-03-02T13:15:00Z")}
    end

    test "near the end of the session the moved interval ends at the end" do
      agent = clock()
      node = session()

      view =
        open(node,
          from: "2026-03-02T16:40:00Z",
          to: "2026-03-02T16:50:00Z",
          at: "2026-03-02T16:45:00Z"
        )

      wait_shown(view, "2026-03-02T16:45:00.000Z")
      view |> element("#history-play") |> render_click()
      advance_clock(agent, 10_000)
      tick(view)
      wait_shown(view, "2026-03-02T16:55:00.000Z")
      assert assigned(view, :interval) == {ms("2026-03-02T16:50:00Z"), ms("2026-03-02T17:00:00Z")}

      # and playback stops at the end, the interval in the address
      advance_clock(agent, 3_600_000)
      tick(view)
      wait_shown(view, "2026-03-02T17:00:00.000Z")

      assert_patch(
        view,
        history_path(node,
          at: iso_ms("2026-03-02T17:00:00Z"),
          from: iso_ms("2026-03-02T16:50:00Z"),
          to: iso_ms("2026-03-02T17:00:00Z")
        )
      )
    end

    test "the Recording link carries the interval back to the history view" do
      node = session()
      view = open(node)

      assert view |> element("#back-to-session") |> render() =~
               ~s(href="/browse/node/#{node.uuid}")

      refute view |> element("#back-to-session") |> render() =~ "from="

      view = open(node, from: "2026-03-02T15:50:00Z", to: "2026-03-02T16:05:00Z")
      href = data_href(view, "#back-to-session")

      assert href ==
               "/browse/node/#{node.uuid}?" <>
                 URI.encode_query(
                   from: iso_ms("2026-03-02T15:50:00Z"),
                   to: iso_ms("2026-03-02T16:05:00Z")
                 )
    end

    test "a definitions load keeps the interval" do
      node = session()

      view =
        open(node,
          from: "2026-03-02T10:00:00Z",
          to: "2026-03-02T10:20:00Z",
          at: "2026-03-02T10:03:00Z"
        )

      wait_shown(view, "2026-03-02T10:03:00.000Z")

      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        SecantService.Topics.system_definitions(),
        {:system_definitions, 2}
      )

      {to, _flash} = assert_redirect(view, 1_000)
      assert to =~ "from=2026-03-02T10%3A00%3A00.000Z"
      assert to =~ "to=2026-03-02T10%3A20%3A00.000Z"
    end

    defp data_href(view, selector) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("href")
      |> List.first()
    end
  end

  describe "the other systems of the session" do
    # `gas` contains the supply `mag5t_x`, which `rack` has too
    defp tree(opts \\ []) do
      node = session()

      systems =
        Map.merge(node.custom_properties["systems"], %{
          "gas" => %{"system" => "Group:0", "modules" => %{"a" => "mag5t_x", "b" => "other"}},
          "other" => %{"system" => "PowerSupply:0", "modules" => %{"current" => "magcur_x"}},
          "rack" => %{"system" => "Group:0", "modules" => %{"a" => "mag5t_x"}}
        })

      fields = Keyword.merge([custom_properties: %{"systems" => systems}], opts)
      query = from n in SecNodes.SecNode, where: n.uuid == ^node.uuid
      Repo.update_all(query, set: fields)
      %{node | equipment_id: Keyword.get(opts, :equipment_id, node.equipment_id)}
    end

    defp contribute(node, root) do
      :ok =
        SecantService.DistributedSystems.remember(root, %{
          system: "Group",
          version: 0,
          description: nil,
          nodes: %{node.equipment_id => %{address: "h:1", roles: []}},
          sessions: %{node.uuid => at("2026-03-02T08:00:00Z")}
        })
    end

    defp menu(view, node, name),
      do: view |> element("#subsystem-" <> hex("#{node.host}:#{node.port}/#{name}")) |> render()

    defp hex(text), do: Base.encode16(text, case: :lower)

    defp back(view) do
      [href] =
        view
        |> element("#back-to-systems")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.attribute("href")

      URI.decode_query(URI.parse(href).query || "")
    end

    test "are in the menu, at the time and with the interval on screen" do
      node = tree()

      query = [
        at: "2026-03-02T10:02:00Z",
        from: "2026-03-02T09:00:00Z",
        to: "2026-03-02T11:00:00Z"
      ]

      view = open(node, query)
      assert menu(view, node, "mag5t_x") =~ "aria-current"
      assert menu(view, node, "gas") =~ "data-label"

      link = menu(view, node, "other")
      assert link =~ "/browse/node/#{node.uuid}/systems/other?"
      for time <- ~w(10%3A02 09%3A00 11%3A00), do: assert(link =~ time)
    end

    test "are not, when there is no other with a view" do
      refute has_element?(open(session()), "#subsystem-menu")
    end

    test "open at the time on screen when playback has moved the interval past it" do
      node = tree()
      me = self()
      clock = start_supervised!({Agent, fn -> 0 end})
      put_env(:system_view_clock, fn -> Agent.get(clock, & &1) end)

      view =
        open(node,
          at: "2026-03-02T10:00:00Z",
          from: "2026-03-02T09:50:00Z",
          to: "2026-03-02T10:05:00Z"
        )

      put_env(:system_view_history_reader, fn ids, at ->
        send(me, {:reading, self()})
        receive do: (:go -> SecNodes.latest_readings(ids, at: at))
      end)

      render_click(view, "play")
      Agent.update(clock, fn _ -> 20_000 end)
      tick(view)
      render(view)
      link = menu(view, node, "other")
      assert link =~ "at=2026-03-02T10%3A00"
      refute link =~ "from="

      Application.delete_env(:secant_service, :system_view_history_reader)
      assert_receive {:reading, reader}
      send(reader, :go)
      render_async(view, 2_000)
    end

    test "decide which row the way back opens" do
      node = tree()
      id = node.equipment_id
      # of the first that contains it
      assert back(open(node)) == %{"system" => "gas", "node" => id}
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}/systems/old_ps")
      assert has_element?(view, "#system-unavailable")
      assert back(view) == %{"system" => "old_ps", "node" => id}

      # shared with a part of a distributed system: the node's own
      contribute(node, "gas")
      assert back(open(node)) == %{"system" => "rack", "node" => id}
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}/systems/other")
      assert back(view) == %{"system" => "gas"}
    end

    test "decide it without an equipment id too, and nothing for one that is gone" do
      node = tree(equipment_id: "")
      assert back(open(node)) == %{"system" => "gas", "node" => "#{node.host}:#{node.port}"}

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{Ecto.UUID.generate()}/systems/gas")
      assert back(view) == %{}
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}/systems/undeclared")
      assert back(view) == %{}
    end
  end

  describe "a view's component" do
    alias SecantServiceWeb.SystemView.Context
    alias SecantServiceWeb.TestSystems.SampleQueue

    test "renders with its state, and its command sends nothing and fails nothing" do
      Application.put_env(:secant_service, :systems, [SampleQueue])

      systems = %{
        "queue1" => %{"system" => "SampleQueue:0", "modules" => %{"queue" => "queue_mod"}}
      }

      node = generate(sec_node(custom_properties: %{"systems" => systems}))

      module =
        generate(
          sec_module(sec_node_id: node.uuid, name: "queue_mod", interface_classes: ["Readable"])
        )

      value = generate(parameter(name: "value", module_id: module.id))

      insert_readings!(value, [{4.0, at("2026-03-02T08:00:00Z")}])
      record_span!(node, at("2026-03-02T08:00:00Z"), at("2026-03-02T09:00:00Z"))

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}/systems/queue1")
      render_async(view, 2_000)

      id =
        Widgets.dom_id(%Context{location: Context.location(node.uuid, "queue1")}, [
          "queue",
          "mover"
        ])

      assert has_element?(view, "#history-body #sv-queue-value", "4.0")
      assert has_element?(view, ~s(#history-body #sv-queue-value [data-mode="historical"]))
      refute has_element?(view, ~s(#history-body #sv-queue-value [data-threshold-ms]))

      assert has_element?(
               view,
               "#history-body #sv-queue-value [data-ts-ms='#{DateTime.to_unix(at("2026-03-02T08:00:00Z"), :millisecond)}']"
             )

      assert has_element?(view, "##{id}-move[disabled]")

      # the event, however the browser came to send it
      view |> with_target("##{id}") |> render_click("move", %{})
      assert has_element?(view, "##{id}-clicks", "1")
      refute has_element?(view, "##{id}-invalid")
      assert has_element?(view, "##{id}-run", "")
      refute_received {:sv_command, _, _, _, _}
    end
  end
end
