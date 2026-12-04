defmodule SecantServiceWeb.SystemNavTest do
  use ExUnit.Case, async: true

  alias SecantServiceWeb.SystemNav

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
    do: SystemNav.node_entries(address, node, views(views), true)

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

  describe "sort/1" do
    defp entry(address, local_name, count),
      do: %{address: address, local_name: local_name, module_count: count}

    test "most modules first, across nodes" do
      sorted =
        SystemNav.sort([
          entry("10.0.0.1:10800", "reactor", 3),
          entry("10.0.0.2:10800", "mag5t", 7),
          entry("10.0.0.1:10800", "gas_dosing", 23)
        ])

      assert Enum.map(sorted, & &1.local_name) == ~w(gas_dosing mag5t reactor)
    end

    test "ties by node address, then by name in natural order" do
      sorted =
        SystemNav.sort([
          entry("b:1", "cryo_0", 5),
          entry("a:1", "cryo_10", 5),
          entry("a:1", "cryo_2", 5)
        ])

      assert Enum.map(sorted, & &1.local_name) == ~w(cryo_2 cryo_10 cryo_0)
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
