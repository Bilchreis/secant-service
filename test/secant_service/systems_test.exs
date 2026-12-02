defmodule SecantService.SystemsTest do
  @moduledoc """
  Bindings from the `systems` node property (SECoP RFC-104): which modules
  play which role in which versioned system, and which systems contain those
  as subsystems.
  """
  use SecantService.DataCase, async: true

  alias SecantService.DescribeMessageTransformer
  alias SecantService.NodeFixtures
  alias SecantService.SecNodes
  alias SecantService.Systems
  alias SecantService.Systems.Binding

  defp sys_node(systems, modules \\ ~w(magcur_x magvolt_x magtemp other)) do
    %{custom_properties: %{"systems" => systems}, modules: Enum.map(modules, &%{name: &1})}
  end

  @power_supply %{
    "mag5t_x" => %{
      "system" => "PowerSupply:0",
      "description" => "X axis",
      "modules" => %{"current" => "magcur_x", "voltage" => "magvolt_x"}
    }
  }

  describe "bindings from the systems property" do
    test "binds each named module with its role" do
      bindings = Systems.bindings(sys_node(@power_supply))

      assert [
               %Binding{
                 local_name: "mag5t_x",
                 system: "PowerSupply",
                 version: 0,
                 role: "current",
                 module: "magcur_x",
                 description: "X axis",
                 parents: []
               }
             ] = bindings["magcur_x"]

      assert [%Binding{role: "voltage", system: "PowerSupply"}] = bindings["magvolt_x"]
      assert Systems.bindings_for(sys_node(@power_supply), "other") == []
    end

    test "a node without systems has no bindings" do
      assert Systems.bindings(%{custom_properties: %{}, modules: [%{name: "a"}]}) == %{}
      assert Systems.bindings(%{custom_properties: nil, modules: []}) == %{}
    end

    test "reads atom keys, as a description has them before it is stored" do
      node = %{
        custom_properties: %{
          systems: %{mag5t_x: %{system: "PowerSupply:0", modules: %{current: "magcur_x"}}}
        },
        modules: [%{name: "magcur_x"}]
      }

      assert [%Binding{local_name: "mag5t_x", role: "current"}] =
               Systems.bindings_for(node, "magcur_x")
    end
  end

  describe "system reference and version" do
    test "no version means version 0, and a version is read" do
      assert {:ok, "PowerSupply", 0} = Systems.parse_reference("PowerSupply")
      assert {:ok, "PowerSupply", 2} = Systems.parse_reference("PowerSupply:2")
      assert {:ok, "PowerSupply", 0} = Systems.parse_reference("PowerSupply:0")
    end

    test "malformed versions drop the entry" do
      for ref <-
            ["PowerSupply:beta", "PowerSupply:", "PowerSupply:1.0", "PowerSupply:-1"] ++
              ["PowerSupply:1\n", ":1", "", 5, nil] do
        assert Systems.parse_reference(ref) == :error, inspect(ref)
      end

      systems =
        Map.put(@power_supply, "bad", %{
          "system" => "PowerSupply:beta",
          "modules" => %{"T" => "magtemp"}
        })

      bindings = Systems.bindings(sys_node(systems))
      assert bindings["magtemp"] == nil
      assert [_] = bindings["magcur_x"]
    end
  end

  describe "subsystems" do
    @magnet Map.put(@power_supply, "mag5t", %{
              "system" => "VectorMagnet:0",
              "modules" => %{"T" => "magtemp", "X" => "mag5t_x"}
            })

    test "a subsystem's modules keep their binding and record the parent" do
      assert [
               %Binding{
                 local_name: "mag5t_x",
                 system: "PowerSupply",
                 role: "current",
                 parents: [%{local_name: "mag5t", system: "VectorMagnet", version: 0, role: "X"}]
               }
             ] = Systems.bindings_for(sys_node(@magnet), "magcur_x")

      # the vector magnet binds only its own module, not the subsystem's again
      assert [%Binding{local_name: "mag5t", role: "T"}] =
               Systems.bindings_for(sys_node(@magnet), "magtemp")
    end

    test "two levels of nesting give the parents innermost first" do
      systems =
        Map.put(@magnet, "lab", %{"system" => "Lab:0", "modules" => %{"magnet" => "mag5t"}})

      assert [
               %{
                 parents: [
                   %{local_name: "mag5t", role: "X"},
                   %{local_name: "lab", role: "magnet"}
                 ]
               }
             ] =
               Systems.bindings_for(sys_node(systems), "magcur_x")
    end

    test "a subsystem contained twice follows the first container by local name" do
      systems = Map.put(@magnet, "rig", %{"system" => "Rig:0", "modules" => %{"x" => "mag5t_x"}})

      assert [%{parents: [%{local_name: "mag5t"}]}] =
               Systems.bindings_for(sys_node(systems), "magcur_x")
    end

    test "a cycle ends" do
      systems = %{
        "a" => %{"system" => "A:0", "modules" => %{"inner" => "b", "m" => "magcur_x"}},
        "b" => %{"system" => "B:0", "modules" => %{"outer" => "a", "m" => "magvolt_x"}}
      }

      assert [%{local_name: "a", parents: [%{local_name: "b"}]}] =
               Systems.bindings_for(sys_node(systems), "magcur_x")

      assert [%{local_name: "b", parents: [%{local_name: "a"}]}] =
               Systems.bindings_for(sys_node(systems), "magvolt_x")
    end
  end

  describe "tree" do
    test "nests subsystems under the systems containing them, with their modules" do
      systems =
        Map.merge(@power_supply, %{
          "mag5t" => %{"system" => "VectorMagnet:2", "modules" => %{"X" => "mag5t_x"}},
          "loose" => %{"system" => "Thermometer", "modules" => %{"t" => "magtemp"}}
        })

      assert [
               %{local_name: "loose", system: "Thermometer", version: 0, subsystems: []},
               %{
                 local_name: "mag5t",
                 version: 2,
                 modules: [],
                 subsystems: [
                   {"X",
                    %{
                      local_name: "mag5t_x",
                      description: "X axis",
                      modules: [{"current", "magcur_x"}, {"voltage", "magvolt_x"}]
                    }}
                 ]
               }
             ] = Systems.tree(sys_node(systems))
    end

    test "a cycle ends, and entries only on a cycle still show" do
      systems = %{
        "a" => %{"system" => "A", "modules" => %{"b" => "b", "m" => "other"}},
        "b" => %{"system" => "B", "modules" => %{"a" => "a"}}
      }

      assert [
               %{
                 local_name: "a",
                 subsystems: [
                   {"b",
                    %{
                      local_name: "b",
                      subsystems: [{"a", %{local_name: "a", repeat?: true, modules: []}}]
                    }}
                 ]
               }
             ] = Systems.tree(sys_node(systems))
    end

    test "a shared subsystem is expanded once, later references are repeats" do
      # three layers of three, each naming all of the next: a tree of every
      # path would have 3 + 9 + 27 nodes below each root
      layer = fn n, next ->
        for i <- 1..3, into: %{} do
          {"l#{n}_#{i}", %{"system" => "S", "modules" => Map.new(next, &{&1, &1})}}
        end
      end

      systems =
        Map.merge(layer.(1, ~w(l2_1 l2_2 l2_3)), layer.(2, ~w(l3_1 l3_2 l3_3)))
        |> Map.merge(layer.(3, ~w(magtemp)))

      tree = Systems.tree(sys_node(systems))
      expanded = expanded_names(tree)

      assert length(tree) == 3
      assert Enum.sort(expanded) == Enum.sort(Map.keys(systems))
    end

    test "orders naturally" do
      systems =
        for i <- [10, 9, 2], into: %{} do
          {"mfc_#{i}", %{"system" => "M", "modules" => %{"flow" => "other"}}}
        end

      assert Enum.map(Systems.tree(sys_node(systems)), & &1.local_name) ==
               ~w(mfc_2 mfc_9 mfc_10)
    end

    test "a node without systems has none" do
      assert Systems.tree(%{custom_properties: %{}, modules: []}) == []
    end
  end

  defp expanded_names(tree) do
    Enum.flat_map(tree, fn
      %{repeat?: true} -> []
      system -> [system.local_name | expanded_names(Enum.map(system.subsystems, &elem(&1, 1)))]
    end)
  end

  describe "entries that bind nothing" do
    test "a role naming neither a module nor an entry is skipped" do
      systems = put_in(@power_supply, ["mag5t_x", "modules", "power"], "magpow_x")
      bindings = Systems.bindings(sys_node(systems))

      assert Map.keys(bindings) |> Enum.sort() == ["magcur_x", "magvolt_x"]
    end

    test "an entry without a modules mapping gives nothing" do
      assert Systems.bindings(sys_node(%{"x" => %{"system" => "PowerSupply:0"}})) == %{}
    end

    test "a value naming both a module and a local system is read as the module" do
      systems =
        Map.merge(@power_supply, %{
          "magtemp" => %{"system" => "Thermo:0", "modules" => %{"t" => "other"}},
          "outer" => %{"system" => "Outer:0", "modules" => %{"thing" => "magtemp"}}
        })

      assert [%{local_name: "outer", role: "thing"}] =
               Systems.bindings_for(sys_node(systems), "magtemp")

      assert [%{local_name: "magtemp", parents: []}] =
               Systems.bindings_for(sys_node(systems), "other")
    end
  end

  describe "reading never fails" do
    test "systems that is not an object gives nothing" do
      assert Systems.bindings(sys_node(["PowerSupply"])) == %{}
      assert Systems.bindings(sys_node("PowerSupply")) == %{}
    end

    test "entries and role values of the wrong type are skipped" do
      systems = %{
        "five" => 5,
        "ps" => %{
          "system" => "PowerSupply:0",
          "modules" => %{"current" => %{"name" => "magcur_x"}, "voltage" => "magvolt_x", "x" => 3}
        },
        "list" => %{"system" => "PowerSupply:0", "modules" => ["magtemp"]},
        "nosys" => %{"system" => %{"name" => "PowerSupply"}, "modules" => %{"t" => "magtemp"}}
      }

      bindings = Systems.bindings(sys_node(systems))
      assert Map.keys(bindings) == ["magvolt_x"]
      assert [%{role: "voltage"}] = bindings["magvolt_x"]
    end
  end

  test "a module in several systems has one binding each, ordered by local name" do
    systems = %{
      "mag5t" => %{"system" => "VectorMagnet:0", "modules" => %{"T" => "magtemp"}},
      "cryo1" => %{"system" => "OrangeCryostat:0", "modules" => %{"T" => "magtemp"}}
    }

    assert [%{local_name: "cryo1"}, %{local_name: "mag5t"}] =
             Systems.bindings_for(sys_node(systems), "magtemp")
  end

  test "the stored node gives the same bindings as the description" do
    systems = %{
      mag5t_x: %{
        system: "PowerSupply:0",
        description: "X axis",
        modules: %{current: "magcur_x", voltage: "magvolt_x"}
      },
      mag5t: %{system: "VectorMagnet:0", modules: %{X: "mag5t_x"}}
    }

    raw =
      "eq-systems"
      |> NodeFixtures.raw_description(%{"magcur_x" => ["value"], "magvolt_x" => ["value"]})
      |> NodeFixtures.put_systems(systems)

    state = NodeFixtures.node_state({~c"127.0.0.1", 1}, raw)
    transformed = DescribeMessageTransformer.transform(state)

    {:ok, record} = SecNodes.upsert_sec_node(transformed)
    stored = SecNodes.get_sec_node!(record.uuid)

    # stored JSON has string keys
    assert %{"systems" => %{"mag5t_x" => _}} = stored.custom_properties

    fresh = %{custom_properties: transformed.custom_properties, modules: transformed.modules}
    assert Systems.bindings(stored) == Systems.bindings(fresh)

    assert [%Binding{role: "current", parents: [%{local_name: "mag5t", role: "X"}]}] =
             Systems.bindings_for(stored, "magcur_x")
  end

  describe "resolving a role path" do
    @magnet %{
      "mag5t" => %{
        "system" => "VectorMagnet:0",
        "modules" => %{"X" => "mag5t_x", "main" => "mag5t_x", "T" => "magtemp"}
      },
      "mag5t_x" => %{
        "system" => "PowerSupply:0",
        "modules" => %{"current" => "magcur_x", "voltage" => "magvolt_x"}
      }
    }

    test "a role of the system itself" do
      assert Systems.resolve(sys_node(@magnet), "mag5t_x", "current") == {:module, "magcur_x"}
      assert Systems.resolve(sys_node(@magnet), "mag5t", "X") == {:system, "mag5t_x"}
    end

    test "a role of a subsystem" do
      assert Systems.resolve(sys_node(@magnet), "mag5t", "X.current") == {:module, "magcur_x"}
    end

    test "a path through a module is missing" do
      assert Systems.resolve(sys_node(@magnet), "mag5t", "T.current") == :error
    end

    test "two roles to one subsystem both resolve" do
      node = sys_node(@magnet)
      assert Systems.resolve(node, "mag5t", "X.current") == {:module, "magcur_x"}
      assert Systems.resolve(node, "mag5t", "main.current") == {:module, "magcur_x"}
      assert Systems.resolve(node, "mag5t", "main.voltage") == {:module, "magvolt_x"}
    end

    test "unknown entries and roles are missing" do
      node = sys_node(@magnet)
      assert Systems.resolve(node, "nope", "current") == :error
      assert Systems.resolve(node, "mag5t_x", "resistance") == :error
      assert Systems.resolve(node, "mag5t_x", "") == :error
      assert Systems.resolve(node, "mag5t", "X.") == :error
      assert Systems.resolve(node, "mag5t_x", nil) == :error
    end

    test "a path that revisits an entry is refused" do
      systems = %{
        "a" => %{"system" => "A:0", "modules" => %{"inner" => "b", "x" => "other"}},
        "b" => %{"system" => "B:0", "modules" => %{"outer" => "a"}},
        "c" => %{"system" => "C:0", "modules" => %{"y" => "magtemp"}},
        "d" => %{"system" => "D:0", "modules" => %{"z" => "magcur_x"}}
      }

      node = sys_node(systems)
      assert Systems.resolve(node, "a", "x") == {:module, "other"}
      assert Systems.resolve(node, "a", "inner.outer.x") == :error
      assert Systems.resolve(node, "a", "inner.outer.inner.x") == :error
      assert Systems.resolve(node, "a", "inner.outer") == :error
    end

    test "role names with a dot cannot be addressed" do
      systems = %{"s" => %{"system" => "S:0", "modules" => %{"a.b" => "magcur_x"}}}
      assert Systems.resolve(sys_node(systems), "s", "a.b") == :error
    end

    test "never fails on malformed systems" do
      for systems <- [["PowerSupply"], 5, nil, %{"s" => 5}, %{"s" => %{"system" => 1}}] do
        assert Systems.resolve(sys_node(systems), "s", "current") == :error
      end

      assert Systems.resolve(%{custom_properties: nil, modules: nil}, "s", "current") == :error
    end

    test "atom-key and string-key descriptions resolve alike" do
      atom_node = %{
        custom_properties: %{
          systems: %{
            mag5t: %{system: "VectorMagnet:0", modules: %{X: "mag5t_x"}},
            mag5t_x: %{system: "PowerSupply:0", modules: %{current: "magcur_x"}}
          }
        },
        modules: [%{name: "magcur_x"}]
      }

      assert Systems.resolve(atom_node, "mag5t", "X.current") == {:module, "magcur_x"}

      assert Systems.resolve(sys_node(@magnet), "mag5t", "X.current") ==
               Systems.resolve(atom_node, "mag5t", "X.current")
    end
  end
end
