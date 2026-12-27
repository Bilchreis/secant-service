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

  test "is on every page and follows the nodes", %{conn: conn} do
    assert html_response(get(conn, ~p"/browse"), 200) =~ "sc-pulse-dock"

    {:ok, view, _html} = live_isolated(conn, PulseLive)
    node_id = unique_node_id()
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    connect_node(node_id, raw_description("eq-pulse", %{"temp" => ["value"]}))
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    send(view.pid, :refresh)
    assert has_element?(view, "#pulse [role=status]")
  end
end
