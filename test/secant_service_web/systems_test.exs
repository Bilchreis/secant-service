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

  describe "matching systems to views" do
    alias SecantServiceWeb.TestSystems.GasManifold
    alias SecantServiceWeb.TestSystems.RaisingView
    alias SecantServiceWeb.TestSystems.VectorMagnet

    defp full(name, params, commands \\ []) do
      %{
        name: name,
        parameters: Enum.map(params, &%{name: &1}),
        commands: Enum.map(commands, &%{name: &1})
      }
    end

    @ps_modules [
      %{
        name: "cur",
        parameters: Enum.map(~w(value target status control_active), &%{name: &1}),
        commands: [%{name: "stop"}, %{name: "go"}]
      },
      %{name: "volt", parameters: [%{name: "value"}], commands: []}
    ]

    test "a definition without a view gives no view" do
      configure([MfcGroup, PowerSupplyAlt])
      assert Systems.views(sys_node(ps(), @ps_modules)) == %{}
    end

    test "a system whose required roles and parameters are present matches" do
      configure([PowerSupply])

      assert %{
               "ps" => %{
                 local_name: "ps",
                 system: "PowerSupply",
                 version: 0,
                 definition: PowerSupply,
                 modules: %{"current" => %{name: "cur"}, "voltage" => %{name: "volt"}},
                 reads: reads,
                 commands: %{"current" => ["stop"]},
                 plots: plots
               }
             } = Systems.views(sys_node(ps(), @ps_modules))

      assert Enum.sort(reads["current"]) == ~w(status target value)
      assert reads["voltage"] == ["value"]
      # the optional role `power` is not mapped: it is not read
      refute Map.has_key?(reads, "power")
      # each role's plot is its own role definition's
      assert %SecantService.PlotDB.LinesPlot{} = plots["current"]
      assert plots["voltage"] == nil
    end

    test "a missing required parameter means no view" do
      configure([PowerSupply])
      modules = [full("cur", ~w(value status)), full("volt", ~w(value))]
      assert Systems.views(sys_node(ps(), modules)) == %{}
    end

    test "an unhandled version means no view" do
      configure([PowerSupply])
      assert Systems.views(sys_node(ps("PowerSupply:1"), @ps_modules)) == %{}
    end

    test "an optional parameter the module lacks is not read" do
      configure([PowerSupply])
      modules = [hd(@ps_modules), full("volt", ~w(status))]

      assert %{"ps" => %{reads: reads, modules: %{"voltage" => %{name: "volt"}}}} =
               Systems.views(sys_node(ps(), modules))

      assert reads["voltage"] == []
    end

    test "a subsystem matches its own view, its parent none" do
      configure([PowerSupply])

      systems =
        Map.merge(ps(), %{"mag5t" => %{"system" => "VectorMagnet:0", "modules" => %{"X" => "ps"}}})

      views = Systems.views(sys_node(systems, @ps_modules))
      assert Map.keys(views) == ["ps"]
    end

    test "a view reads roles of subsystems, through two aliases" do
      configure([VectorMagnet])

      systems =
        Map.merge(ps(), %{
          "mag5t" => %{"system" => "VectorMagnet:0", "modules" => %{"X" => "ps", "main" => "ps"}}
        })

      assert %{"mag5t" => %{modules: modules, reads: reads}} =
               Systems.views(sys_node(systems, @ps_modules))

      assert %{name: "cur"} = modules["X.current"]
      assert %{name: "cur"} = modules["main.current"]
      assert reads["main.current"] == ["value"]
    end

    test "a view with no role definitions matches by its own declarations" do
      configure([GasManifold])

      systems = %{
        "gas1" => %{"system" => "GasManifold:0", "modules" => %{"manifold" => "manifold1"}}
      }

      assert %{"gas1" => %{definition: GasManifold, plots: %{"manifold" => nil}}} =
               Systems.views(sys_node(systems, [full("manifold1", ~w(valves value))]))

      # no module matches a role definition, so the dashboard keeps its card
      assert Systems.matches(sys_node(systems, [full("manifold1", ~w(valves value))])) == %{}
    end

    test "a view of optional devices matches with all, some or none of them" do
      configure([SecantServiceWeb.TestSystems.GasAnalysis])

      # the gas analysis `ga`, with a subsystem per device: {role, device role, module}
      analysis = fn devices ->
        for {role, inner, module} <- devices,
            into: %{
              "ga" => %{
                "system" => "GasAnalysis:0",
                "modules" => Map.new(devices, fn {role, _, _} -> {role, role <> "_sys"} end)
              }
            },
            do: {role <> "_sys", %{"system" => "Device", "modules" => %{inner => module}}}
      end

      # the FTIR's entry names a module the node does not have
      systems =
        analysis.([
          {"ms", "spectrum", "ms1"},
          {"gc", "concentration", "gc1"},
          {"ftir", "concentration", "ftir1"}
        ])

      modules = [full("ms1", ~w(status)), full("gc1", ~w(status))]

      assert %{"ga" => %{modules: modules_by_role}} = Systems.views(sys_node(systems, modules))
      assert Enum.sort(Map.keys(modules_by_role)) == ["gc.concentration", "ms.spectrum"]

      # no device at all: still a view
      assert %{"ga" => %{modules: none}} = Systems.views(sys_node(analysis.([]), []))
      assert none == %{}
    end

    test "the first matching definition in configuration order is used" do
      configure([RaisingView, PowerSupplyAlt, PowerSupply])

      assert %{"ps" => %{definition: PowerSupply}} =
               ExUnit.CaptureLog.with_log(fn -> Systems.views(sys_node(ps(), @ps_modules)) end)
               |> elem(0)
    end

    test "a definition that raises counts as no match, and matching never fails" do
      configure([RaisingView])

      {views, log} =
        ExUnit.CaptureLog.with_log(fn -> Systems.views(sys_node(ps(), @ps_modules)) end)

      assert views == %{}
      assert log =~ "raised while matching"

      # a view/1 that returns no view: no match, the next definition decides
      configure([SecantServiceWeb.TestSystems.BadView, PowerSupply])

      {views, log} =
        ExUnit.CaptureLog.with_log(fn -> Systems.views(sys_node(ps(), @ps_modules)) end)

      assert %{"ps" => %{definition: PowerSupply}} = views
      assert log =~ "from view/1"

      configure([PowerSupply])

      for systems <- [["PowerSupply"], 5, nil, %{"ps" => 5}] do
        assert Systems.views(sys_node(systems, @ps_modules)) == %{}
      end
    end

    test "what a view expects may be absent, and is reported by its level" do
      configure([SecantServiceWeb.TestSystems.Slot])

      slot = fn modules ->
        %{
          "slot1" => %{"system" => "Slot:0", "modules" => modules},
          "control" => %{"system" => "Control:0", "modules" => %{"sensor" => "temp"}}
        }
      end

      queue = full("q", ~w(value status), ["stop"])

      assert %{"slot1" => match} = Systems.views(sys_node(slot.(%{"queue" => "q"}), [queue]))
      assert Map.keys(match.modules) == ["queue"]
      # a role named at several levels has the strictest
      assert match.absent == %{
               "temperature.sensor" => :expected,
               "sensor" => :expected,
               "pressure" => :optional
             }

      # there: read, of its parameters those the module has
      systems = slot.(%{"queue" => "q", "temperature" => "control", "sensor" => "s"})
      modules = [queue, full("temp", ~w(value)), full("s", ~w(value))]
      assert %{"slot1" => match} = Systems.views(sys_node(systems, modules))
      assert match.absent == %{"pressure" => :optional}
      assert match.reads["temperature.sensor"] == ["value"]
      assert match.reads["sensor"] == ["value"]
      assert Enum.sort(match.reads["queue"]) == ["status", "value"]

      # only what is required decides about the match
      assert Systems.views(sys_node(slot.(%{"temperature" => "control"}), modules)) == %{}
    end

    test "lacking/2 names the required roles, or their parameters, that are absent" do
      configure([PowerSupply])
      lacking = fn systems, modules -> Systems.lacking(sys_node(systems, modules), "ps") end

      assert lacking.(ps("PowerSupply:0", %{"voltage" => "volt"}), @ps_modules) ==
               [{"current", :absent}]

      # the entry names a module the node does not have
      assert lacking.(ps(), []) == [{"current", :absent}]
      assert lacking.(ps(), [full("cur", ~w(value))]) == [{"current", ["target", "status"]}]
      # no view for the version, or no such system
      assert lacking.(ps("PowerSupply:1"), @ps_modules) == nil
      assert lacking.(%{}, @ps_modules) == nil
    end

    test "view_pages fetches the body from the definition" do
      configure([PowerSupply])
      match = Systems.views(sys_node(ps(), @ps_modules))["ps"]
      assert [%{key: nil, body: body}] = Systems.view_pages(match)
      assert is_function(body, 1)
      assert Systems.view_pages(%{definition: RaisingView, version: 0}) == nil
    end
  end
end
