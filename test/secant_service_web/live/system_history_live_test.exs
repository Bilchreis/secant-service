defmodule SecantServiceWeb.SystemHistoryLiveTest do
  @moduledoc """
  The historical view of a SECoP system: the state at a chosen time, the
  timeline with its gaps, scrubbing with slow and failing reads, playback,
  and the time in the address.
  """
  use SecantService.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Widgets
  alias SecantServiceWeb.TestSystems.PowerSupply

  @endpoint SecantServiceWeb.Endpoint

  @status_info %{
    "type" => "tuple",
    "members" => [
      %{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}},
      %{"type" => "string"}
    ]
  }

  setup do
    for key <- [:systems, :system_view_history_reader, :system_view_clock, :system_view_tick_ms] do
      previous = Application.fetch_env(:secant_service, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:secant_service, key, value)
          :error -> Application.delete_env(:secant_service, key)
        end
      end)
    end

    Application.put_env(:secant_service, :systems, [PowerSupply])
    # ticks only when a test sends one
    Application.put_env(:secant_service, :system_view_tick_ms, 3_600_000)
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

    params = %{value: value, target: target}
    extra = for {p, v, t} <- Keyword.get(opts, :extra, []), do: {Map.fetch!(params, p), v, t}

    readings =
      [{target, 2.0, "2026-03-02T10:00:00Z"}, {target, 3.0, "2026-03-02T10:05:00Z"}] ++
        [{status, [100, "idle"], "2026-03-02T08:00:00Z"}] ++
        for(h <- 8..16, h != 12, do: {value, h * 1.0, "2026-03-02T#{pad(h)}:00:00Z"}) ++ extra

    rows = for {p, v, t} <- readings, do: Storage.to_row(v, p, at(t), %{})
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    for {from, to} <- Keyword.get(opts, :spans, [{"08", "12"}, {"13", "17"}]) do
      {:ok, _} =
        SecNodes.record_span(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          started_at: at("2026-03-02T#{from}:00:00Z"),
          alive_until: at("2026-03-02T#{to}:00:00Z"),
          ended_at: at("2026-03-02T#{to}:00:00Z"),
          end_reason: :stopped
        })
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

  describe "opening" do
    test "a recorded session shows the view read-only, at its end" do
      node = session()
      view = open(node)

      assert has_element?(view, "#history-body #sv-body")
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

      # another node's state changes nothing
      send(view.pid, {:state_change, "elsewhere:1", %{state: :disconnected}})
      assert has_element?(view, "#open-live")

      send(view.pid, {:state_change, address, %{state: :disconnected}})
      refute has_element?(view, "#open-live")
    end

    test "the header and the timeline stay in view" do
      view = open(session())
      assert has_element?(view, "#history-controls.sticky #history-timeline")
    end

    @tag :capture_log
    test "a recording that cannot be read says so, not that the session is gone" do
      node = session()
      :meck.new(SecNodes, [:passthrough])
      on_exit(fn -> :meck.unload() end)
      :meck.expect(SecNodes, :spans_of_session, fn _uuid -> {:error, :timeout} end)

      {:ok, view, _html} = live(build_conn(), history_path(node, []))
      assert has_element?(view, "#system-unavailable", "The recording could not be read")
      refute has_element?(view, "#history-timeline")

      render_click(view, "scrub", %{"at" => 1})
      assert has_element?(view, "#system-unavailable", "The recording could not be read")
    end

    test "a time in the address shows the state then" do
      node = session()
      view = open(node, at: "2026-03-02T10:03:00Z")
      wait_shown(view, "2026-03-02T10:03:00.000Z")
      assert has_element?(view, "#sv-current", "10.0")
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

      # 10:06: the reading of 10:00 and both targets lie in the window
      t = ms("2026-03-02T10:06:00Z")
      render_hook(view, "scrub", %{"at" => t})
      assert_push_event(view, "sv-cursor", %{at: ^t}, 2_000)
      render_async(view, 2_000)

      assert_push_event(view, "spark-init-" <> ^id, %{end: ^t} = history, 2_000)
      assert [[at_10, _]] = history["value"]
      assert at_10 == ms("2026-03-02T10:00:00Z")

      assert history["target"] == [
               [ms("2026-03-02T10:00:00Z"), 2.0],
               [ms("2026-03-02T10:05:00Z"), 3.0]
             ]

      # 10:12: the first target is before the window and still in force at its start
      t = ms("2026-03-02T10:12:00Z")
      render_hook(view, "scrub", %{"at" => t})
      assert_push_event(view, "sv-cursor", %{at: ^t}, 2_000)
      render_async(view, 2_000)
      assert_push_event(view, "spark-init-" <> ^id, %{end: ^t} = history, 2_000)
      assert history["value"] == []

      assert history["target"] == [
               [ms("2026-03-02T10:02:00Z"), 2.0],
               [ms("2026-03-02T10:05:00Z"), 3.0]
             ]

      # the trend of a parameter other than the value starts with the
      # reading in force, as a setting is recorded only when it changes
      id_target = Widgets.sparkline_id(node.uuid, "current", "target")
      view |> with_target("#" <> id_target) |> render_hook("spark-ready", %{})
      assert_push_event(view, "spark-init-" <> ^id_target, %{end: ^t} = of_target, 2_000)

      assert of_target["value"] == [
               [ms("2026-03-02T10:02:00Z"), 2.0],
               [ms("2026-03-02T10:05:00Z"), 3.0]
             ]

      refute Map.has_key?(of_target, "target")

      # a recorded trend takes no live readings
      send(view.pid, {:plot_data, [{"magcur_x", "value", [[2.0, %{t: 1.0}]]}]})
      render(view)
      add = "spark-add-" <> id
      %{proxy: {ref, _topic, _}} = view
      refute_receive {^ref, {:push_event, ^add, _}}
    end
  end

  describe "scrubbing" do
    defp slow_reader(test_pid, ms) do
      fn ids, at ->
        send(test_pid, {:read, at})
        Process.sleep(ms)
        SecNodes.latest_readings(ids, at: at)
      end
    end

    defp reads(acc \\ []) do
      receive do
        {:read, at} -> reads([at | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    test "a fast drag with slow reads shows intermediate states and ends at the release" do
      node = session()
      view = open(node)
      Application.put_env(:secant_service, :system_view_history_reader, slow_reader(self(), 150))

      times = for h <- [9, 10, 11, 13, 14, 15], do: ms("2026-03-02T#{pad(h)}:00:00Z")

      for t <- times do
        render_hook(view, "scrub", %{"at" => t})
        Process.sleep(60)
      end

      render_hook(view, "scrub_end", %{"at" => List.last(times)})
      wait_shown(view, "2026-03-02T15:00:00.000Z")
      assert has_element?(view, "#sv-current", "15.0")

      read = reads()
      # intermediate states were read and shown, not every step, the last one last
      assert length(read) > 1 and length(read) < length(times)
      assert List.last(read) == History.end_of_ms(List.last(times))
    end

    test "a failing read is not retried, and a newer request is still read" do
      node = session()
      view = open(node)
      test_pid = self()
      fail_at = ms("2026-03-02T09:00:00Z")

      Application.put_env(:secant_service, :system_view_history_reader, fn ids, at ->
        send(test_pid, {:read, at})

        if div(DateTime.to_unix(at, :millisecond), 1000) == div(fail_at, 1000) do
          Process.sleep(100)
          raise "database down"
        end

        SecNodes.latest_readings(ids, at: at)
      end)

      ExUnit.CaptureLog.capture_log(fn ->
        render_hook(view, "scrub", %{"at" => fail_at})
        # lands while the failing read runs
        render_hook(view, "scrub_end", %{"at" => ms("2026-03-02T14:00:00Z")})
        wait_shown(view, "2026-03-02T14:00:00.000Z")
      end)

      ExUnit.CaptureLog.capture_log(fn ->
        render_hook(view, "scrub", %{"at" => fail_at})
        Process.sleep(300)
      end)

      failed =
        for at <- reads(),
            div(DateTime.to_unix(at, :millisecond), 1000) == div(fail_at, 1000),
            do: at

      assert length(failed) == 2

      # the next scrub reads again
      render_hook(view, "scrub", %{"at" => ms("2026-03-02T10:00:00Z")})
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
      {:ok, agent} = Agent.start_link(fn -> start end)
      Application.put_env(:secant_service, :system_view_clock, fn -> Agent.get(agent, & &1) end)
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

      Application.put_env(:secant_service, :system_view_history_reader, slow_reader(self(), 50))
      view |> element("#history-speed-600") |> render_click()
      view |> element("#history-play") |> render_click()

      # 62 min of recorded time: 1 min to the first gap (10–11), the whole
      # second span (11–12), the second gap (12–13), then 1 min of the third
      advance_clock(agent, div(62 * 60_000, 600))
      tick(view)
      wait_shown(view, "2026-03-02T13:01:00.000Z")

      shown_before = ms("2026-03-02T13:01:00Z")
      # the reads up to here
      _ = reads()

      # three more minutes of recorded time, one per tick
      for _ <- 1..3 do
        advance_clock(agent, 100)
        tick(view)
      end

      wait_shown(view, "2026-03-02T13:04:00.000Z")
      after_gaps = Enum.map(reads(), &DateTime.to_unix(&1, :millisecond))

      assert after_gaps != []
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

    test "slow reads while playing still move the view forward" do
      agent = clock()
      node = session()
      view = open(node, at: "2026-03-02T09:00:00Z")
      wait_shown(view, "2026-03-02T09:00:00.000Z")
      Application.put_env(:secant_service, :system_view_history_reader, slow_reader(self(), 200))

      view |> element("#history-play") |> render_click()

      for _ <- 1..5 do
        advance_clock(agent, 30_000)
        tick(view)
        Process.sleep(60)
      end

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

      %Ash.BulkResult{status: :success} =
        SecNodes.insert_readings([Storage.to_row(4.0, value, at("2026-03-02T08:00:00Z"), %{})])

      {:ok, _} =
        SecNodes.record_span(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          started_at: at("2026-03-02T08:00:00Z"),
          alive_until: at("2026-03-02T09:00:00Z"),
          ended_at: at("2026-03-02T09:00:00Z"),
          end_reason: :stopped
        })

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}/systems/queue1")
      render_async(view, 2_000)

      id = Widgets.dom_id(%{location: Context.location(node.uuid, "queue1")}, ["queue", "mover"])
      assert has_element?(view, "#history-body #sv-queue-value", "4.0")
      assert has_element?(view, "##{id}-move[disabled]")

      # the event, however the browser came to send it
      view |> with_target("##{id}") |> render_click("move", %{})
      assert has_element?(view, "##{id}-clicks", "1")
      refute has_element?(view, "##{id}-invalid")
      assert has_element?(view, "##{id}-run", "")
      refute_received {:sv_command, _, _, _}
    end
  end
end
