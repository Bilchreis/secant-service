defmodule SecantServiceWeb.PulseLiveTest do
  @moduledoc "What the pulse on every page says about the equipment."
  use SecantServiceWeb.ConnCase, async: false, node: true

  alias SecantServiceWeb.PulseLive

  defp state_of(n, attrs \\ %{}) do
    Map.merge(
      %{
        node_id: {~c"127.0.0.1", n},
        pubsub_topic: "127.0.0.1:#{n}",
        equipment_id: "eq_#{n}",
        state: :initialized,
        active: true,
        disconnected_at: nil
      },
      attrs
    )
  end

  test "is steady while everything is connected and records" do
    assert %{level: :steady, title: "All steady", nodes: []} =
             PulseLive.pulse([state_of(1), state_of(2)])

    assert %{level: :none} = PulseLive.pulse([])
  end

  test "names what is offline first, then what is paused" do
    offline = state_of(1, %{state: :disconnected})
    paused = state_of(2, %{active: false})

    assert %{level: :away, title: "1 offline", nodes: [%{equipment_id: "eq_1"}]} =
             PulseLive.pulse([offline, paused, state_of(3)])

    assert %{level: :paused, nodes: [%{equipment_id: "eq_2"}]} =
             PulseLive.pulse([paused, state_of(3)])

    assert %{level: :joining} = PulseLive.pulse([state_of(1, %{state: :connecting}), state_of(3)])
  end

  test "an earlier address of connected equipment is not missing" do
    old = state_of(1, %{state: :disconnected, equipment_id: "cryo"})
    assert %{level: :steady} = PulseLive.pulse([old, state_of(2, %{equipment_id: "cryo"})])
  end

  test "one address that records is enough, whatever the others do" do
    for {a, b} <- [{1, 2}, {2, 1}] do
      nodes = [
        state_of(a, %{active: false, equipment_id: "cryo"}),
        state_of(b, %{equipment_id: "cryo"})
      ]

      assert %{level: :steady} = PulseLive.pulse(nodes)
    end
  end

  test "the page can show, and say, that it lost the service", %{conn: conn} do
    {:ok, view, _html} = live_isolated(conn, PulseLive)

    eventually(fn ->
      has_element?(view, "#pulse a [role=status] .sc-pulse-lost", "Not connected")
    end)

    # no name of its own, which would go on saying the last state
    refute has_element?(view, "#pulse a[aria-label]")
  end

  test "is on every page and follows the nodes", %{conn: conn} do
    assert html_response(get(conn, ~p"/browse"), 200) =~ "sc-pulse-dock"

    {:ok, view, _html} = live_isolated(conn, PulseLive)
    eventually(fn -> has_element?(view, "#pulse[data-level=none]") end)

    node_id = unique_node_id()
    connect_node(node_id, raw_description("eq-pulse", %{"temp" => ["value"]}))

    eventually(fn ->
      has_element?(view, "#pulse[data-level=steady] [role=status]", "1 recording")
    end)
  end

  test "says why this copy of the service does not record, and when it does", %{conn: conn} do
    {:ok, view, _html} = live_isolated(conn, PulseLive)

    for {reason, text} <- [
          other_copy: "Another copy records",
          database: "Database away",
          soon: "Starting"
        ] do
      set_recording_status({:waiting, reason})
      waiting = "#pulse[data-level=waiting] [role=status]"
      eventually(fn -> has_element?(view, waiting, text) end)
      assert has_element?(view, waiting, "Not recording")
    end

    set_recording_status(:recording)
    eventually(fn -> has_element?(view, "#pulse[data-level=none]") end)
  end

  test "is not steady while a connected node is not recorded", %{conn: conn} do
    node_id = unique_node_id()
    connect_node(node_id, raw_description("eq-pulse", %{"temp" => ["value"]}))

    {:ok, view, _html} = live_isolated(conn, PulseLive)
    eventually(fn -> has_element?(view, "#pulse[data-level=steady]", "1 recording") end, 5_000)

    # its client goes on without them, and they are not started again soon
    interval = Application.fetch_env!(:secant_service, :node_retry_interval)
    Application.put_env(:secant_service, :node_retry_interval, 30_000)
    on_exit(fn -> Application.put_env(:secant_service, :node_retry_interval, interval) end)
    :ok = SecantService.NodeSupervisor.stop_node_services(node_id)
    send(view.pid, {:node_services_stopped, node_id})
    eventually(fn -> has_element?(view, "#pulse[data-level=joining]", "1 of 1") end)
  end

  test "is not steady while only the last session's services run", %{conn: conn} do
    node_id = unique_node_id()
    state = connect_node(node_id, raw_description("eq-pulse", %{"temp" => ["value"]}))

    {:ok, view, _html} = live_isolated(conn, PulseLive)
    eventually(fn -> has_element?(view, "#pulse[data-level=steady]", "1 recording") end, 5_000)

    SecantService.FakeNodeStatem.put_state(node_id, %{state | uuid: Ecto.UUID.generate()})
    send(view.pid, :description_change)
    eventually(fn -> has_element?(view, "#pulse[data-level=joining]", "1 of 1") end)
  end

  test "is not steady while a node does not answer", %{conn: conn} do
    [answers, stalls] = for _ <- 1..2, do: unique_node_id()

    for {node_id, n} <- [{answers, 1}, {stalls, 2}],
        do: connect_node(node_id, raw_description("eq-#{n}", %{"temp" => ["value"]}))

    {:ok, view, _html} = live_isolated(conn, PulseLive)
    eventually(fn -> has_element?(view, "#pulse[data-level=steady]", "2 recording") end, 5_000)

    SecantService.FakeNodeStatem.set_delay(stalls, 400)
    send(view.pid, :state_change)
    eventually(fn -> has_element?(view, "#pulse[data-level=joining]", "1 of 2") end)

    # asks again by itself
    SecantService.FakeNodeStatem.set_delay(stalls, 0)
    eventually(fn -> has_element?(view, "#pulse[data-level=steady]", "2 recording") end, 5_000)
  end
end
