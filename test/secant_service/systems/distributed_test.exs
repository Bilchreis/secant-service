defmodule SecantService.Systems.DistributedTest do
  @moduledoc "Assembling systems from the parts several nodes declare (draft RFC-110)."
  use ExUnit.Case, async: true

  alias SecantService.Systems
  alias SecantService.Systems.Distributed

  defp node(port, equipment_id, systems, modules) do
    {{~c"10.0.0.1", port},
     %{
       uuid: "uuid-#{port}",
       equipment_id: equipment_id,
       modules: Enum.map(modules, &%{name: &1}),
       custom_properties: %{
         "systems" =>
           Map.new(systems, fn {name, {system, roles}} ->
             {name, %{"system" => system, "description" => name, "modules" => roles}}
           end)
       }
     }}
  end

  # a hotel of one slot over a potentiostat and a temperature node, which
  # name the slot and a module differently or alike as they please
  defp potentiostat(port \\ 1, id \\ "pot", root \\ "hotel1") do
    node(
      port,
      id,
      %{
        root => {"Hotel", %{"slot1" => "s1"}},
        "s1" => {"Slot", %{"potentiostat" => "channel1"}},
        "channel1" => {"Potentiostat", %{"queue" => "dev1"}}
      },
      ["dev1"]
    )
  end

  defp temperature(port \\ 2, id \\ "temp", root \\ "hotel1") do
    node(
      port,
      id,
      %{
        root => {"Hotel", %{"slot1" => "slot1"}},
        "slot1" => {"Slot", %{"temperature" => "sensor1"}},
        "sensor1" => {"Sensor", %{"temperature" => "dev1"}}
      },
      ["dev1"]
    )
  end

  defp problems(nodes) do
    [assembly] = Distributed.assemble(nodes)
    assembly.problems
  end

  test "nodes with a blank equipment id are different ones, named by their address" do
    assert [assembly] = Distributed.assemble([temperature(2, ""), potentiostat(1, "")])
    assert assembly.problems == []
    assert Enum.map(assembly.contributors, & &1.node_id) == [{~c"10.0.0.1", 1}, {~c"10.0.0.1", 2}]
    assert Enum.map(assembly.contributors, & &1.equipment_id) == [nil, nil]
  end

  test "merges by role, whatever each node calls the subsystem" do
    assert [assembly] = Distributed.assemble([temperature(), potentiostat()])
    assert assembly.problems == []
    assert assembly.root == "hotel1"
    assert assembly.system == "Hotel"
    assert Enum.map(assembly.contributors, & &1.equipment_id) == ["pot", "temp"]

    assert Systems.resolve(assembly.node, "hotel1", "slot1") == {:system, "hotel1.slot1"}

    # both modules are `dev1` on their node
    assert {:module, queue} =
             Systems.resolve(assembly.node, "hotel1", "slot1.potentiostat.queue")

    assert {:module, sensor} =
             Systems.resolve(assembly.node, "hotel1.slot1", "temperature.temperature")

    assert {{~c"10.0.0.1", 1}, %{name: "dev1"}} = assembly.modules[queue]
    assert {{~c"10.0.0.1", 2}, %{name: "dev1"}} = assembly.modules[sensor]
  end

  test "two hotels keep their equally named subsystems apart" do
    nodes = [
      potentiostat(1, "pot_a", "hotel1"),
      temperature(2, "temp_a", "hotel1"),
      potentiostat(3, "pot_b", "hotel2"),
      temperature(4, "temp_b", "hotel2")
    ]

    assert [one, two] = Distributed.assemble(nodes)
    assert {one.root, two.root} == {"hotel1", "hotel2"}
    assert one.problems == [] and two.problems == []
    assert Enum.map(two.contributors, & &1.equipment_id) == ["pot_b", "temp_b"]
  end

  test "a subsystem's name connects no nodes" do
    a = temperature(1, "a", "hotel1")
    b = temperature(2, "b", "hotel2")
    assert [%{contributors: [_]}, %{contributors: [_]}] = Distributed.assemble([a, b])
  end

  test "a subsystem shared by two roots is under both, without mixing other nodes in" do
    gas = %{"gas" => {"Gas", %{"flow" => "mfc"}}}

    shared =
      node(
        1,
        "gas",
        Map.merge(gas, %{
          "hotel1" => {"Hotel", %{"gas" => "gas"}},
          "hotel2" => {"Hotel", %{"gas" => "gas"}}
        }),
        ["mfc"]
      )

    sensor =
      node(
        2,
        "sensor",
        %{"hotel1" => {"Hotel", %{"gas" => "g"}}, "g" => {"Gas", %{"pressure" => "p"}}},
        ["p"]
      )

    assert [one, two] = Distributed.assemble([shared, sensor])
    assert {:module, _} = Systems.resolve(one.node, "hotel1", "gas.flow")
    assert {:module, _} = Systems.resolve(one.node, "hotel1", "gas.pressure")
    assert {:module, _} = Systems.resolve(two.node, "hotel2", "gas.flow")
    assert Systems.resolve(two.node, "hotel2", "gas.pressure") == :error
  end

  test "a single node's system is an assembly of one" do
    assert [%{contributors: [_], problems: []}] = Distributed.assemble([potentiostat()])
  end

  test "of two nodes with one equipment id only the first takes part" do
    assert [%{contributors: [%{address: "10.0.0.1:1"}], problems: []}] =
             Distributed.assemble([potentiostat(5, "pot"), potentiostat(1, "pot")])
  end

  test "of two nodes with one equipment id a connected one takes part" do
    nodes = [{first, _}, {second, _}] = [potentiostat(1, "pot"), potentiostat(5, "pot")]

    for {disconnected, address} <- [
          {[first], "10.0.0.1:5"},
          {[second], "10.0.0.1:1"},
          {[first, second], "10.0.0.1:1"}
        ] do
      assert [%{contributors: [%{address: ^address}], problems: []}] =
               Distributed.assemble(nodes, disconnected)
    end
  end

  describe "problems" do
    test "a root that contains itself" do
      other = node(2, "b", %{"hotel1" => {"Hotel", %{"self" => "hotel1"}}}, [])

      assert ["hotel1.self: “hotel1” contains itself on b"] =
               problems([potentiostat(1, "a"), other])
    end

    @tag timeout: 10_000
    test "names that give many systems one path are not followed" do
      systems =
        Map.new(1..40, fn i ->
          {"s#{i}", {"S", %{"a" => "s#{i + 1}", "a.a" => "s#{i + 1}"}}}
        end)

      systems = Map.put(systems, "s41", {"S", %{}})
      problems = problems([node(1, "a", systems, [])])
      assert length(problems) == 40
      assert "s1: role “a.a” is not a SECoP name" in problems
    end

    test "two nodes provide one module role" do
      assert [problem] = problems([potentiostat(1, "a"), potentiostat(2, "b")])
      assert problem == "hotel1.slot1.potentiostat.queue is provided by a (dev1) and b (dev1)"
    end

    test "a module on one node, a system on the other" do
      other = node(2, "b", %{"hotel1" => {"Hotel", %{"slot1" => "m"}}}, ["m"])

      assert ["hotel1.slot1 is a module on b and a system on a"] =
               problems([potentiostat(1, "a"), other])
    end

    test "different schemas or versions" do
      other = node(2, "b", %{"hotel1" => {"Hotel:1", %{}}}, [])

      assert ["hotel1 is a Hotel:0 on a and a Hotel:1 on b"] =
               problems([potentiostat(1, "a"), other])
    end

    test "a reference to nothing, and one in a circle" do
      assert [text] = problems([node(1, "a", %{"r" => {"R", %{"x" => "gone"}}}, [])])
      assert text =~ "does not exist on a"

      circle = %{"r" => {"R", %{"x" => "s"}}, "s" => {"S", %{"y" => "s"}}}
      assert [text] = problems([node(1, "a", circle, [])])
      assert text =~ "contains itself"
    end

    test "names that differ only in case" do
      a = node(1, "a", %{"hotel" => {"H", %{"x" => "m"}}}, ["m"])
      b = node(2, "b", %{"Hotel" => {"H", %{"y" => "m"}}}, ["m"])
      assert [%{problems: [_]}, %{problems: [_]}] = Distributed.assemble([a, b])

      # two names of one node are its own business
      both = %{"hotel" => {"H", %{"x" => "m"}}, "Hotel" => {"H", %{"x" => "m"}}}

      assert [%{problems: [], similar: []}, %{problems: [], similar: []}] =
               Distributed.assemble([node(1, "a", both, ["m"])])

      b = node(2, "b", %{"hotel" => {"H", %{"X" => "m"}}}, ["m"])
      assert [problem] = problems([a, b])
      assert problem =~ "roles"
    end

    test "names that cannot be part of a path" do
      assert [_] = problems([node(1, "a", %{"r" => {"R", %{"x.y" => "m"}}}, ["m"])])
    end

    test "subsystems shared at every level do not multiply without end" do
      systems =
        Map.new(1..40, fn n ->
          {"s#{n}", {"S", if(n < 40, do: %{"a" => "s#{n + 1}", "b" => "s#{n + 1}"}, else: %{})}}
        end)

      assert Enum.any?(problems([node(1, "a", systems, [])]), &(&1 =~ "more than"))

      # and leave the systems of other nodes alone
      assemblies =
        Distributed.assemble([node(9, "a", systems, []), potentiostat(), temperature()])

      assert %{problems: [], contributors: [_, _]} = Enum.find(assemblies, &(&1.root == "hotel1"))
    end

    test "a chain of subsystems ends as well" do
      systems =
        Map.new(1..6000, fn n -> {"s#{n}", {"S", %{"a" => "s#{n + 1}"}}} end)

      assert Enum.any?(problems([node(1, "a", systems, [])]), &(&1 =~ "more than"))
    end

    test "two unrelated nodes with a complete system of one name" do
      cryo = %{"cryo1" => {"Cryostat", %{"sample" => "ts"}}}
      nodes = [node(1, "lab_a", cryo, ["ts"]), node(2, "lab_b", cryo, ["ts"])]
      assert problems(nodes) == ["cryo1.sample is provided by lab_a (ts) and lab_b (ts)"]
    end
  end

  test "malformed properties are no systems" do
    broken =
      {{~c"h", 1},
       %{uuid: "u", equipment_id: nil, modules: nil, custom_properties: %{"systems" => [1]}}}

    assert Distributed.assemble([broken]) == []
  end
end
