defmodule SecantServiceWeb.SystemNavTest do
  use ExUnit.Case, async: true

  alias SecantServiceWeb.SystemNav

  defmodule Drawn do
    @moduledoc false
    def thumbnail(version) when version in [0, 1], do: fn _assigns -> {:safe, "<path />"} end
  end

  @online %{online?: true, disconnected_at: nil, state: :initialized}

  # a node with `systems` (local name => {reference, roles}) and every module
  # named in `modules`
  defp node(systems, modules) do
    %{
      equipment_id: "eq",
      modules: Enum.map(modules, &%{name: &1}),
      custom_properties: %{
        "systems" =>
          Map.new(systems, fn {name, {reference, roles}} ->
            {name, %{"system" => reference, "modules" => roles}}
          end)
      }
    }
  end

  defp views(names), do: Map.new(names, &{&1, %{}})

  defp entries(node, views, address \\ "a:1"),
    do: SystemNav.node_entries(address, node, views(views), @online)

  defp names(entry), do: Enum.map(entry.members, &{&1.local_name, &1.depth, &1.view?})

  defp gas do
    node(
      %{
        "gas_dosing" => {"GasDosing:0", %{"mfc1" => "mfc_1", "mfc2" => "mfc_2", "bp" => "bp1"}},
        "mfc_1" => {"Mfc:0", %{"flow" => "f1"}},
        "mfc_2" => {"Mfc:0", %{"flow" => "f2"}}
      },
      ~w(f1 f2 bp1)
    )
  end

  describe "node_entries/4" do
    test "a top-level system with a view and subsystems with views" do
      assert [entry] = entries(gas(), ~w(gas_dosing mfc_1 mfc_2))
      assert entry.local_name == "gas_dosing"
      assert entry.target == "gas_dosing"
      assert entry.key == "a:1/gas_dosing"
      assert names(entry) == [{"gas_dosing", 0, true}, {"mfc_1", 1, true}, {"mfc_2", 1, true}]
    end

    test "a viewless top-level system opens its first subsystem with a view" do
      assert [entry] = entries(gas(), ~w(mfc_2 mfc_1))
      assert entry.target == "mfc_1"
      assert names(entry) == [{"gas_dosing", 0, false}, {"mfc_1", 1, true}, {"mfc_2", 1, true}]
    end

    test "no view anywhere in the tree gives no entry" do
      assert entries(gas(), []) == []
    end

    test "a viewless container stays as a label, a viewless leaf is dropped" do
      node =
        node(
          %{
            "top" => {"Top:0", %{"a" => "mid", "b" => "leaf"}},
            "mid" => {"Mid:0", %{"x" => "inner"}},
            "inner" => {"Inner:0", %{"m" => "m1"}},
            "leaf" => {"Leaf:0", %{"m" => "m2"}}
          },
          ~w(m1 m2)
        )

      assert [entry] = entries(node, ~w(top inner))
      assert names(entry) == [{"top", 0, true}, {"mid", 1, false}, {"inner", 2, true}]
    end

    test "a shared subsystem is listed once, under the system reaching it first" do
      node =
        node(
          %{
            "a_sys" => {"A:0", %{"s" => "shared"}},
            "b_sys" => {"B:0", %{"s" => "shared", "m" => "m2"}},
            "shared" => {"S:0", %{"m" => "m1"}}
          },
          ~w(m1 m2)
        )

      assert [a, b] = entries(node, ~w(a_sys b_sys shared))
      assert names(a) == [{"a_sys", 0, true}, {"shared", 1, true}]
      assert names(b) == [{"b_sys", 0, true}]
    end

    test "two top-level systems on one node give two entries with their own members" do
      node =
        node(
          %{
            "gas_dosing" => {"GasDosing:0", %{"mfc1" => "mfc_1"}},
            "mfc_1" => {"Mfc:0", %{"flow" => "f1"}},
            "reactor" => {"Reactor:0", %{"t" => "temp"}}
          },
          ~w(f1 temp)
        )

      assert [gas, reactor] = entries(node, ~w(gas_dosing mfc_1 reactor))
      assert names(gas) == [{"gas_dosing", 0, true}, {"mfc_1", 1, true}]
      assert names(reactor) == [{"reactor", 0, true}]
    end
  end

  describe "module_count" do
    test "counts the modules of the system and its subsystems" do
      assert [%{module_count: 3}] = entries(gas(), ~w(gas_dosing))
    end

    test "a module reached through two roles counts once" do
      node =
        node(
          %{
            "mag5t" => {"VectorMagnet:0", %{"X" => "mag5t_x", "main" => "mag5t_x"}},
            "mag5t_x" => {"PowerSupply:0", %{"current" => "magcur_x", "c2" => "magcur_x"}}
          },
          ~w(magcur_x)
        )

      assert [%{module_count: 1}] = entries(node, ~w(mag5t))
    end

    test "a shared subsystem's modules count for both systems" do
      node =
        node(
          %{
            "a_sys" => {"A:0", %{"s" => "shared"}},
            "b_sys" => {"B:0", %{"s" => "shared", "m" => "m2"}},
            "shared" => {"S:0", %{"m" => "m1"}}
          },
          ~w(m1 m2)
        )

      assert [%{module_count: 1}, %{module_count: 2}] = entries(node, ~w(a_sys b_sys))
    end

    test "a cycle ends" do
      node =
        node(
          %{
            "top" => {"Top:0", %{"in" => "a"}},
            "a" => {"A:0", %{"next" => "b", "m" => "m1"}},
            "b" => {"B:0", %{"back" => "a", "m" => "m2"}}
          },
          ~w(m1 m2)
        )

      assert [%{module_count: 2}] = entries(node, ~w(top))
    end
  end

  describe "tabs/2" do
    # an entry of a node: online, or disconnected at the given minute
    defp entry(address, equipment_id, local_name, count, connection \\ :online) do
      Map.merge(
        %{
          key: SystemNav.key(address, local_name),
          address: address,
          equipment_id: equipment_id,
          local_name: local_name,
          module_count: count
        },
        case connection do
          :online -> @online
          at -> %{online?: false, disconnected_at: at, state: :disconnected}
        end
      )
    end

    defp tab_names(tabs), do: Enum.map(tabs, & &1.shown.local_name)

    test "the same system on several nodes of one equipment id has one tab" do
      entries = [
        entry("a:1", "lab", "reactor", 3, ~U[2026-01-01 11:05:00Z]),
        entry("a:3", "lab", "reactor", 3),
        entry("a:2", "lab", "reactor", 3, ~U[2026-01-01 14:32:00Z])
      ]

      assert [tab] = SystemNav.tabs(entries, "z:1")
      assert Enum.map(tab.members, & &1.address) == ~w(a:3 a:2 a:1)
      assert tab.primary.address == "a:3"
      assert tab.shown.address == "a:3"
    end

    test "the same name on two equipment ids, or on nodes without one, stays apart" do
      entries = [
        entry("a:1", "lab_a", "reactor", 3),
        entry("a:2", "lab_b", "reactor", 3),
        entry("a:3", nil, "reactor", 3),
        entry("a:4", nil, "reactor", 3)
      ]

      assert length(SystemNav.tabs(entries, nil)) == 4
    end

    test "a distributed system has a tab of its own, whatever a node is called" do
      entries = [
        entry("distributed", "2 nodes", "hotel", 3),
        entry("distributed", "2 nodes", "magnet", 3),
        entry("a:1", "2 nodes", "hotel", 3)
      ]

      tabs = SystemNav.tabs(entries, "distributed")
      assert Enum.map(tabs, &length(&1.members)) == [1, 1, 1]

      # the key stays when it gains or loses a node
      [tab] = SystemNav.tabs([entry("distributed", "3 nodes", "magnet", 3)], nil)
      assert tab.key in Enum.map(tabs, & &1.key)
    end

    test "two systems of one equipment id have two tabs" do
      entries = [entry("a:1", "lab", "gas", 3), entry("a:1", "lab", "reactor", 2)]
      assert tab_names(SystemNav.tabs(entries, nil)) == ~w(gas reactor)
    end

    test "most modules first, across nodes" do
      tabs =
        SystemNav.tabs(
          [
            entry("10.0.0.1:10800", "a", "reactor", 3),
            entry("10.0.0.2:10800", "b", "mag5t", 7),
            entry("10.0.0.1:10800", "a", "gas_dosing", 23)
          ],
          nil
        )

      assert tab_names(tabs) == ~w(gas_dosing mag5t reactor)
    end

    test "ties by equipment id, then by name in natural order" do
      tabs =
        SystemNav.tabs(
          [
            entry("a:1", "lab_b", "cryo_0", 5),
            entry("b:1", "lab_a", "cryo_10", 5),
            entry("b:1", "lab_a", "cryo_2", 5)
          ],
          nil
        )

      assert tab_names(tabs) == ~w(cryo_2 cryo_10 cryo_0)
    end

    test "the order stays when a node moves to another port" do
      mag = entry("m:5", "lab_b", "mag", 5)

      for port <- [1, 9] do
        assert tab_names(SystemNav.tabs([mag, entry("m:#{port}", "lab_a", "cryo", 5)], nil)) ==
                 ~w(cryo mag)
      end
    end

    test "shows a disconnected node on screen and opens the connected one" do
      entries = [
        entry("a:1", "lab", "reactor", 3),
        entry("a:2", "lab", "reactor", 3, ~U[2026-01-01 14:32:00Z])
      ]

      assert [tab] = SystemNav.tabs(entries, "a:2")
      assert tab.shown.address == "a:2"
      assert tab.primary.address == "a:1"
      assert tab.online_count == 1
    end

    test "the tab of a subsystem on screen is the one of its top-level system" do
      others = entries(gas(), ~w(gas_dosing mfc_1), "b:1")
      own = entries(gas(), ~w(gas_dosing mfc_1), "a:1")
      entries = others ++ own

      current = SystemNav.current(entries, "a:1", "mfc_1")
      assert [%{shown: %{key: key}}] = SystemNav.tabs(entries, "a:1")
      assert key == current.key
    end
  end

  describe "groups/1" do
    defp rail_entry(address, equipment_id, name, count, online? \\ true) do
      Map.merge(@online, %{
        key: SystemNav.key(address, name),
        address: address,
        equipment_id: equipment_id,
        local_name: name,
        target: name,
        module_count: count,
        online?: online?,
        members: []
      })
    end

    defp groups(entries) do
      for group <- entries |> SystemNav.tabs(nil) |> SystemNav.groups(),
          do: {group.heading, group.address, Enum.map(group.tabs, & &1.shown.local_name)}
    end

    test "the systems of an equipment id stay together, at the place of the largest" do
      assert groups([
               rail_entry("a:1", "gas", "gas_dosing", 23),
               rail_entry("b:1", "magnet", "mag5t", 4),
               rail_entry("a:1", "gas", "reactor", 2)
             ]) == [{"Gas", "a:1", ["gas_dosing", "reactor"]}, {"Magnet", "b:1", ["mag5t"]}]
    end

    test "the channels of a potentiostat are in natural order" do
      names = for n <- 1..10, do: "potentiostat_channel#{n}"
      entries = for name <- Enum.shuffle(names), do: rail_entry("a:1", "sim_gamry", name, 5)
      assert groups(entries) == [{"Sim Gamry", "a:1", names}]
    end

    test "each distributed system is a group, in the order of the tabs" do
      assert groups([
               rail_entry("distributed", "3 nodes", "hotel1", 10),
               rail_entry("a:1", "gas", "gas_dosing", 5),
               rail_entry("distributed", "2 nodes", "hotel2", 2)
             ]) == [
               {nil, nil, ["hotel1"]},
               {"Gas", "a:1", ["gas_dosing"]},
               {nil, nil, ["hotel2"]}
             ]
    end

    test "systems on different nodes of an equipment id have no address in common" do
      assert groups([
               rail_entry("a:1", "lab_a", "gas_dosing", 5),
               rail_entry("a:2", "lab_a", "reactor", 2, false)
             ]) == [{"Lab A", nil, ["gas_dosing", "reactor"]}]
    end

    test "nodes without an equipment id are headed by their address" do
      assert groups([rail_entry("a:1", nil, "reactor", 2), rail_entry("a:2", "", "reactor", 2)]) ==
               [{"a:1", nil, ["reactor"]}, {"a:2", nil, ["reactor"]}]
    end
  end

  test "the drawing is that of the system, or else of the one its tab opens" do
    match = &%{definition: &1, version: 0}
    node = gas()
    entry = fn views -> hd(SystemNav.node_entries("a:1", node, views, @online)) end

    assert entry.(%{"gas_dosing" => match.(Gas), "mfc_1" => match.(Mfc)}).drawing == {Gas, 0}
    assert entry.(%{"mfc_1" => match.(Mfc)}).drawing == {Mfc, 0}
    assert entry.(%{"gas_dosing" => %{}}).drawing == nil
  end

  test "marks/1 tells tabs with the same drawing apart" do
    tab = &%{shown: %{key: &1, local_name: &1, drawing: &2}}

    assert SystemNav.marks([
             tab.("hotel1", {Drawn, 0}),
             tab.("hotel_b", {Drawn, 0}),
             tab.("cell", {Drawn, 1}),
             # these show letters: their definition draws nothing
             tab.("mfc1", {Mfc, 0}),
             tab.("mfc2", {Mfc, 0}),
             tab.("other", nil),
             tab.("another", nil)
           ]) == %{"hotel1" => "1", "hotel_b" => "hb"}
  end

  test "short_name/1" do
    for {name, short} <- [
          {"potentiostat_channel1", "pc1"},
          {"abstraction_layer", "al"},
          {"HZB_sotex_hotel1", "Hsh1"},
          {"cryo_0", "c0"},
          {"hotel", "hot"},
          {"hotel12", "hot12"},
          {"mag5t", "mag"},
          {"a_b_c_d_e_f_g", "abcde"},
          {"___", "___"},
          {"größe", "grö"}
        ],
        do: assert(SystemNav.short_name(name) == short, name)
  end

  describe "connection/2" do
    test "online takes the client to be initialized with the session" do
      state = %{state: :initialized, uuid: "u", disconnected_at: nil}
      assert %{online?: true} = SystemNav.connection(state, "u")
      assert %{online?: false} = SystemNav.connection(state, "other")
      assert %{online?: false} = SystemNav.connection(%{state | state: :connected}, "u")
      assert %{online?: false, disconnected_at: nil} = SystemNav.connection(nil, "u")
    end

    test "put_connection/2 sets and clears the time of the disconnect" do
      at = ~U[2026-01-01 14:32:00Z]
      state = %{state: :disconnected, uuid: "u", disconnected_at: at}
      entries = entries(gas(), ~w(gas_dosing))

      lost = SystemNav.put_connection(entries, SystemNav.connection(state, "u"))
      assert [%{online?: false, disconnected_at: ^at}] = lost
      assert SystemNav.put_connection(lost, @online) == entries
    end
  end

  describe "current/3" do
    setup do
      {:ok, entries: entries(gas(), ~w(gas_dosing mfc_1))}
    end

    test "a top-level system and a nested subsystem find their entry", %{entries: entries} do
      assert %{local_name: "gas_dosing"} = SystemNav.current(entries, "a:1", "gas_dosing")
      assert %{local_name: "gas_dosing"} = SystemNav.current(entries, "a:1", "mfc_1")
    end

    test "an unknown name or another node finds nothing", %{entries: entries} do
      assert SystemNav.current(entries, "a:1", "nope") == nil
      assert SystemNav.current(entries, "b:1", "mfc_1") == nil
    end
  end
end
