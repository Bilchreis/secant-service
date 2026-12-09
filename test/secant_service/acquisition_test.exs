defmodule SecantService.AcquisitionTest do
  use ExUnit.Case, async: true

  alias SecantService.Acquisition

  defp mod(name, classes \\ ["AcquisitionChannel", "Readable"], props \\ %{}),
    do: %{name: name, interface_classes: classes, custom_properties: props}

  defp controller(channels, key \\ "acquisition_channels"),
    do: mod("ctrl", ["AcquisitionController"], %{key => channels})

  test "channels lists roles with their modules, the time channel first" do
    ctrl = controller(%{"monitor" => "mon", "t" => "timer", "detector" => "gone"})
    modules = [ctrl, mod("mon"), mod("timer")]

    assert [{"t", "timer", %{name: "timer"}}, {"detector", "gone", nil}, {"monitor", "mon", _}] =
             Acquisition.channels(ctrl, modules)
  end

  test "reads the property with atom keys, as it comes straight from a description" do
    ctrl = controller(%{t: :timer}, :acquisition_channels)
    assert [{"t", "timer", %{name: "timer"}}] = Acquisition.channels(ctrl, [ctrl, mod("timer")])
  end

  test "channel_names holds only channels that exist and are claimed by a controller" do
    ctrl = controller(%{"t" => "timer", "x" => "gone"})
    modules = [ctrl, mod("timer"), mod("loose")]

    assert Acquisition.channel_names(modules) == MapSet.new(["timer"])
  end

  test "a module without the property is not a controller with channels" do
    assert Acquisition.channels(mod("ctrl", ["AcquisitionController"]), []) == []
    refute Acquisition.controller?(mod("timer"))
  end

  test "controller_of finds the controller and the role" do
    ctrl = controller(%{"t" => "timer"})
    assert {%{name: "ctrl"}, "t"} = Acquisition.controller_of(mod("timer"), [ctrl])
    assert Acquisition.controller_of(mod("other"), [ctrl]) == nil
  end

  describe "recordable_channels" do
    defp channel(name, commands, params \\ []) do
      name
      |> mod()
      |> Map.merge(%{commands: commands, parameters: params})
    end

    defp command(name, result, argument \\ nil),
      do: %{name: name, result: result, argument: argument}

    defp array(type, unit \\ nil) do
      members = if unit, do: %{"type" => type, "unit" => unit}, else: %{"type" => type}
      %{"type" => "array", "maxlen" => 1_000_000, "members" => members}
    end

    @matrix %{
      "type" => "matrix",
      "elementtype" => "<u4",
      "names" => ["x", "y"],
      "maxlen" => [100, 100]
    }

    test "the nodebook potentiostat, as its sim describes itself" do
      roles = ~w(t potential current cycle sequence temperature)
      ctrl = controller(Map.new(roles, &{&1, "queue_#{&1}"}))

      results = %{
        "t" => array("double", "s"),
        "potential" => array("double", "V"),
        "current" => array("double", "A"),
        "cycle" => array("int"),
        "sequence" => array("int"),
        "temperature" => array("double", "°C")
      }

      channels =
        for role <- roles, do: channel("queue_#{role}", [command("_get_data", results[role])])

      recordable = Acquisition.recordable_channels(ctrl, [ctrl | channels])

      assert Enum.map(recordable, &{&1.role, &1.channel, &1.command, &1.kind, &1.unit}) == [
               {"t", "queue_t", "_get_data", {:array, :f8}, "s"},
               {"current", "queue_current", "_get_data", {:array, :f8}, "A"},
               {"cycle", "queue_cycle", "_get_data", {:array, :i8}, nil},
               {"potential", "queue_potential", "_get_data", {:array, :f8}, "V"},
               {"sequence", "queue_sequence", "_get_data", {:array, :i8}, nil},
               {"temperature", "queue_temperature", "_get_data", {:array, :f8}, "°C"}
             ]

      assert hd(recordable).result == results["t"]
    end

    test "get_data wins over _get_data" do
      ctrl = controller(%{"t" => "timer"})

      timer =
        channel("timer", [
          command("_get_data", array("int")),
          command("get_data", array("double"))
        ])

      assert [%{command: "get_data", kind: {:array, :f8}}] =
               Acquisition.recordable_channels(ctrl, [ctrl, timer])
    end

    test "a matrix channel takes the unit of its value" do
      ctrl = controller(%{"image" => "det"})

      det =
        channel("det", [command("get_data", @matrix)], [
          %{name: "value", datainfo: %{"type" => "double", "unit" => "cts"}}
        ])

      assert [%{role: "image", kind: :matrix, unit: "cts", result: @matrix}] =
               Acquisition.recordable_channels(ctrl, [ctrl, det])
    end

    test "channels without usable get_data are left out, the others kept" do
      ctrl =
        controller(%{
          "t" => "timer",
          "s" => "text",
          "b" => "flags",
          "n" => "none",
          "a" => "arg",
          "gone" => "missing",
          "plain" => "readable"
        })

      modules = [
        ctrl,
        channel("timer", [command("get_data", array("double"))]),
        channel("text", [command("get_data", %{"type" => "string"})]),
        channel("flags", [command("get_data", array("bool"))]),
        channel("none", []),
        channel("arg", [command("get_data", array("double"), %{"type" => "int"})]),
        "readable"
        |> mod(["Readable"])
        |> Map.put(:commands, [command("get_data", array("double"))])
      ]

      assert [%{channel: "timer"}] = Acquisition.recordable_channels(ctrl, modules)
    end

    test "recordable_controllers pairs each controller with its channels" do
      ctrl = controller(%{"t" => "timer"})
      other = mod("ctrl2", ["AcquisitionController"], %{"acquisition_channels" => %{"x" => "y"}})
      timer = channel("timer", [command("get_data", array("double"))])

      assert [{%{name: "ctrl"}, [%{channel: "timer"}]}] =
               Acquisition.recordable_controllers([ctrl, other, timer, channel("y", [])])
    end
  end

  describe "goal_progress" do
    test "is the share of the goal reached, capped to 0..1" do
      assert Acquisition.goal_progress(2.5, 10) == 0.25
      assert Acquisition.goal_progress(12, 10) == 1.0
      assert Acquisition.goal_progress(-1, 10) == 0.0
    end

    test "is nil for a disabled goal, a goal of zero or values that are not numbers" do
      assert Acquisition.goal_progress(2.5, 10, false) == nil
      assert Acquisition.goal_progress(2.5, 0) == nil
      assert Acquisition.goal_progress([1, 2], 10) == nil
      assert Acquisition.goal_progress(nil, 10) == nil
    end
  end
end
