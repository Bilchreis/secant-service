defmodule SecantService.NodeGroupsTest do
  use ExUnit.Case, async: true

  alias SecantService.NodeGroups

  @noon ~U[2026-01-01 12:00:00Z]

  defp online(address, id \\ "eq"),
    do: %{address: address, equipment_id: id, online?: true, disconnected_at: nil}

  # disconnected `minutes` after noon; nil: never connected
  defp offline(address, minutes, id \\ "eq") do
    at = minutes && DateTime.add(@noon, minutes, :minute)
    %{address: address, equipment_id: id, online?: false, disconnected_at: at}
  end

  defp addresses(members), do: Enum.map(members, & &1.address)

  test "groups by equipment id, and keeps nodes without one apart" do
    groups =
      NodeGroups.group(
        [
          online("h:1", "a"),
          online("h:2", "a"),
          online("h:3", "b"),
          offline("h:4", nil, nil),
          offline("h:5", nil, nil),
          offline("h:6", nil, "")
        ],
        nil
      )

    assert groups |> Enum.map(&{&1.key, addresses(&1.members)}) |> Enum.sort() == [
             {{:equipment, "a"}, ["h:1", "h:2"]},
             {{:equipment, "b"}, ["h:3"]},
             {{:node, "h:4"}, ["h:4"]},
             {{:node, "h:5"}, ["h:5"]},
             {{:node, "h:6"}, ["h:6"]}
           ]
  end

  test "an equipment id that reads like an address is no node's key" do
    assert NodeGroups.dom_id({:equipment, "h:1"}) != NodeGroups.dom_id({:node, "h:1"})
  end

  test "online by address with ports as numbers, then the last to disconnect, then never connected" do
    members = [
      offline("h:3", nil),
      offline("h:10803", 5),
      online("h:10802"),
      offline("h:2", nil),
      offline("h:10804", 152),
      online("h:9999"),
      offline("h:10801", 5)
    ]

    assert members |> NodeGroups.sort_members() |> addresses() ==
             ~w(h:9999 h:10802 h:10804 h:10801 h:10803 h:2 h:3)
  end

  test "the node on screen is primary only while online" do
    on_screen = online("h:2")
    assert NodeGroups.primary([online("h:1"), on_screen], "h:2") == on_screen
    assert NodeGroups.primary([online("h:1"), offline("h:2", 1)], "h:2").address == "h:1"
    assert NodeGroups.primary([online("h:1"), on_screen], nil).address == "h:1"
  end

  test "with none online the last to disconnect is primary, also with another on screen" do
    members = [offline("h:1", 5), offline("h:2", 152), offline("h:3", nil)]
    assert NodeGroups.primary(members, nil).address == "h:2"
    assert NodeGroups.primary(members, "h:1").address == "h:2"
  end

  test "shows the node on screen, else the primary one, and counts the online ones" do
    members = [online("h:1"), online("h:4"), offline("h:2", 1)]

    assert [%{shown: %{address: "h:2"}, primary: %{address: "h:1"}, online_count: 2}] =
             NodeGroups.group(members, "h:2")

    assert [%{shown: %{address: "h:1"}}] = NodeGroups.group(members, "h:9")
  end

  test "is named by the equipment id, or by the address without one" do
    assert NodeGroups.display_name(online("h:1", "sim_gas_dosing")) == "Sim Gas Dosing"
    assert NodeGroups.display_name(online("h:1", nil)) == "h:1"

    assert for(id <- ["a_1", "", nil], do: NodeGroups.name(id, "h:1")) == ["a_1", "h:1", "h:1"]
  end

  test "a paused node counts as online, one that does not answer as offline" do
    nodes =
      for {state, active} <- [initialized: false, could_not_initialize: true], into: %{} do
        {state, %{pubsub_topic: to_string(state), state: state, active: active}}
      end

    assert %{"initialized" => true, "could_not_initialize" => false} =
             nodes |> NodeGroups.from_nodes() |> Map.new(&{&1.address, &1.online?})
  end
end
