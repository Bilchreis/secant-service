defmodule SecantServiceWeb.SystemsTest do
  @moduledoc """
  Matching a node's modules to the configured system definitions: system
  name, version, role and required parameters, and the order rules.
  """
  use ExUnit.Case, async: false

  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.TestSystems.MfcGroup
  alias SecantServiceWeb.TestSystems.PlotOnly
  alias SecantServiceWeb.TestSystems.PowerSupply
  alias SecantServiceWeb.TestSystems.PowerSupplyAlt

  setup do
    for key <- [:systems, :disabled_systems] do
      previous = Application.fetch_env(:secant_service, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:secant_service, key, value)
          :error -> Application.delete_env(:secant_service, key)
        end
      end)
    end

    :ok
  end

  defp configure(systems), do: Application.put_env(:secant_service, :systems, systems)

  defp mod(name, params), do: %{name: name, parameters: Enum.map(params, &%{name: &1})}

  defp sys_node(systems, modules) do
    %{custom_properties: %{"systems" => systems}, modules: modules}
  end

  defp ps(ref \\ "PowerSupply:0", modules \\ %{"current" => "cur", "voltage" => "volt"}),
    do: %{"ps" => %{"system" => ref, "modules" => modules}}

  @modules [
    %{name: "cur", parameters: [%{name: "value"}, %{name: "target"}, %{name: "control_active"}]},
    %{name: "volt", parameters: [%{name: "value"}]}
  ]

  describe "finding system definitions" do
    alias SecantServiceWeb.Systems.DiscoveryProbe

    setup do
      Application.delete_env(:secant_service, :systems)
      Application.delete_env(:secant_service, :disabled_systems)
      :ok
    end

    test "finds definitions under SecantServiceWeb.Systems without registration" do
      found = Systems.discovered()

      assert DiscoveryProbe in found
      # other modules there, and definitions elsewhere, are not systems
      refute SecantServiceWeb.Systems.Components in found
      refute PowerSupply in found
      assert found == Enum.sort(found)
      assert Systems.configured() == found

      node =
        sys_node(
          %{"p" => %{"system" => "DiscoveryProbe:0", "modules" => %{"probe" => "cur"}}},
          @modules
        )

      assert %{system: DiscoveryProbe, role: PlotOnly} = Systems.matches(node)["cur"]
    end

    test "a disabled definition is left out" do
      Application.put_env(:secant_service, :disabled_systems, [DiscoveryProbe])
      refute DiscoveryProbe in Systems.configured()
    end

    test "an explicit list replaces discovery" do
      configure([PowerSupply])
      assert Systems.configured() == [PowerSupply]

      Application.put_env(:secant_service, :disabled_systems, [PowerSupply])
      assert Systems.configured() == []
    end
  end

  describe "definitions from the directory" do
    alias SecantServiceWeb.RuntimeSystems
    alias SecantServiceWeb.Systems.DiscoveryProbe

    @describetag :tmp_dir

    setup do
      Application.delete_env(:secant_service, :systems)
      Application.delete_env(:secant_service, :disabled_systems)
      RuntimeSystems.setup_cleanup()
    end

    defp probe_node(role \\ "probe") do
      sys_node(
        %{"p" => %{"system" => "DiscoveryProbe:0", "modules" => %{role => "cur"}}},
        @modules
      )
    end

    test "a directory definition is found, ahead of the built-in ones", %{tmp_dir: dir} do
      %{definition: mfc} = RuntimeSystems.definition(dir, system: "MfcGroup", role: "group")
      assert {:ok, %{generation: 1}} = RuntimeSystems.load(dir)

      assert Systems.configured() == [mfc | Systems.discovered()]
      assert Systems.generation() == 1

      node =
        sys_node(
          %{"m" => %{"system" => "MfcGroup:0", "modules" => %{"group" => "cur"}}},
          @modules
        )

      assert %{system: ^mfc} = Systems.matches(node)["cur"]
    end

    test "an explicit list leaves an unlisted directory definition out", %{tmp_dir: dir} do
      %{definition: definition} =
        RuntimeSystems.definition(dir, system: "MfcGroup", role: "group")

      assert {:ok, _} = RuntimeSystems.load(dir)

      configure([PowerSupply])
      assert Systems.configured() == [PowerSupply]
      refute definition in Systems.configured()
    end

    test "a disabled directory definition is left out", %{tmp_dir: dir} do
      %{definition: definition} =
        RuntimeSystems.definition(dir, system: "MfcGroup", role: "group")

      assert {:ok, _} = RuntimeSystems.load(dir)

      Application.put_env(:secant_service, :disabled_systems, [definition])
      refute definition in Systems.configured()
    end

    test "a directory definition wins over a built-in one for the same role", %{tmp_dir: dir} do
      assert %{system: DiscoveryProbe} = Systems.matches(probe_node())["cur"]

      %{definition: definition, role: role} =
        RuntimeSystems.definition(dir, system: "DiscoveryProbe", role: "probe")

      assert {:ok, _} = RuntimeSystems.load(dir)
      assert %{system: ^definition, role: ^role} = Systems.matches(probe_node())["cur"]
    end

    test "a role only the built-in definition has still matches it", %{tmp_dir: dir} do
      RuntimeSystems.definition(dir, system: "DiscoveryProbe", role: "other")
      assert {:ok, _} = RuntimeSystems.load(dir)

      assert %{system: DiscoveryProbe, role: PlotOnly} =
               Systems.matches(probe_node("probe"))["cur"]
    end
  end

  test "no systems configured gives no matches" do
    configure([])
    assert Systems.matches(sys_node(ps(), @modules)) == %{}
  end

  test "a matching version and role match the role module" do
    configure([PowerSupply])
    matches = Systems.matches(sys_node(ps(), @modules))

    assert %{role: PowerSupply.Current, system: PowerSupply, binding: %{role: "current"}} =
             matches["cur"]

    assert %{role: PowerSupply.Voltage} = matches["volt"]
  end

  test "an unhandled version, a role without a module and a missing parameter fall back" do
    configure([PowerSupply])

    assert Systems.matches(sys_node(ps("PowerSupply:1"), @modules)) == %{}

    assert Systems.matches(sys_node(ps("PowerSupply:0", %{"resistance" => "cur"}), @modules)) ==
             %{}

    no_control = [mod("cur", ~w(value)), mod("volt", ~w(value))]
    matches = Systems.matches(sys_node(ps(), no_control))
    refute Map.has_key?(matches, "cur")
    assert %{role: PowerSupply.Voltage} = matches["volt"]
  end

  test "a module bound twice uses its first binding by local name" do
    configure([PowerSupply, MfcGroup])

    systems = %{
      "b_ps" => %{"system" => "PowerSupply:0", "modules" => %{"current" => "cur"}},
      "a_mfc" => %{"system" => "MfcGroup:0", "modules" => %{"group" => "cur"}}
    }

    assert %{system: MfcGroup, binding: %{local_name: "a_mfc"}} =
             Systems.matches(sys_node(systems, @modules))["cur"]
  end

  test "two system modules for one name match in configuration order" do
    configure([PowerSupplyAlt, PowerSupply])
    assert %{role: PlotOnly} = Systems.matches(sys_node(ps(), @modules))["cur"]

    configure([PowerSupply, PowerSupplyAlt])
    assert %{role: PowerSupply.Current} = Systems.matches(sys_node(ps(), @modules))["cur"]

    # the first definition doesn't handle version 1; the next one does
    assert %{role: PlotOnly} = Systems.matches(sys_node(ps("PowerSupply:1"), @modules))["cur"]
  end

  test "a module inside a subsystem matches its inner system" do
    configure([PowerSupply])

    systems =
      Map.put(ps(), "magnet", %{"system" => "VectorMagnet:0", "modules" => %{"X" => "ps"}})

    assert %{role: PowerSupply.Current, binding: %{parents: [%{local_name: "magnet"}]}} =
             Systems.matches(sys_node(systems, @modules))["cur"]
  end

  test "shown_parameters lists the declared pairs of matched roles with a card" do
    configure([PowerSupply, MfcGroup])

    systems =
      Map.put(ps(), "mfc", %{"system" => "MfcGroup:0", "modules" => %{"group" => "group"}})

    modules = @modules ++ [mod("group", ~w(value))]
    shown = Systems.shown_parameters(Systems.matches(sys_node(systems, modules)))

    assert shown ==
             MapSet.new([{"cur", "value"}, {"cur", "control_active"}, {"volt", "value"}])
  end
end
