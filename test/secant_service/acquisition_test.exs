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

  describe "activity_source" do
    @status %{name: "status", datainfo: %{"type" => "tuple"}}

    defp with_status(module), do: Map.merge(module, %{sec_node_id: "n1", parameters: [@status]})

    test "a listed channel gets its controller and the controller's status, recordable or not" do
      ctrl = with_status(controller(%{"t" => "timer", "spectrum" => "ms"}))
      # neither has get_data; ms would be a spectrum
      modules = [ctrl, mod("timer"), mod("ms")]

      assert %{sec_node_id: "n1", controller: "ctrl", status_parameter: @status} =
               Acquisition.activity_source(mod("ms"), modules)

      assert Acquisition.activity_source(mod("timer"), modules).controller == "ctrl"
    end

    test "the controller itself gets none, even when it lists itself" do
      ctrl = with_status(controller(%{"t" => "ctrl"}))
      assert Acquisition.activity_source(ctrl, [ctrl]) == nil
    end

    test "a channel listed by two controllers gets none" do
      a = with_status(controller(%{"t" => "timer"}))
      b = with_status(%{controller(%{"t" => "timer"}) | name: "ctrl2"})
      modules = [a, b, mod("timer")]

      assert length(Acquisition.controllers_of(mod("timer"), modules)) == 2
      assert {%{name: "ctrl"}, "t"} = Acquisition.controller_of(mod("timer"), modules)
      assert Acquisition.activity_source(mod("timer"), modules) == nil
    end

    test "an unlisted module, and a controller without status, give none" do
      ctrl = with_status(controller(%{"t" => "timer"}))
      assert Acquisition.activity_source(mod("loose"), [ctrl, mod("loose")]) == nil

      bare = Map.put(controller(%{"t" => "timer"}), :parameters, [])
      assert Acquisition.activity_source(mod("timer"), [bare, mod("timer")]) == nil
    end

    test "activity_sources maps every module that has one" do
      ctrl = with_status(controller(%{"t" => "timer"}))

      assert %{"timer" => %{controller: "ctrl"}} =
               Acquisition.activity_sources([ctrl, mod("timer")])

      assert map_size(Acquisition.activity_sources([ctrl, mod("timer")])) == 1
    end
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

  describe "channel_source, sources_by_module, and xy_source_from_channels" do
    @matrix_1d %{
      "type" => "matrix",
      "elementtype" => "<f8",
      "names" => ["sample"],
      "maxlen" => [10_000_000]
    }

    @matrix_2d %{
      "type" => "matrix",
      "elementtype" => "<u4",
      "names" => ["x", "y"],
      "maxlen" => [100, 100]
    }

    defp buffered_channel(name, unit) do
      data_info = @matrix_1d

      since_result = %{
        "type" => "struct",
        "members" => %{"data" => data_info, "acquisition" => %{"type" => "double"}}
      }

      %{
        name: name,
        sec_node_id: "node-1",
        interface_classes: ["_BufferedAcquisitionChannel", "AcquisitionChannel", "Readable"],
        custom_properties: %{},
        commands: [
          %{name: "_get_data", result: data_info, argument: nil},
          %{name: "_get_data_since", result: since_result, argument: %{"type" => "int"}}
        ],
        parameters:
          if(unit,
            do: [%{name: "value", datainfo: %{"type" => "double", "unit" => unit}}],
            else: []
          )
      }
    end

    defp eoc_channel(name, unit, data_info \\ @matrix_1d) do
      %{
        name: name,
        sec_node_id: "node-1",
        interface_classes: ["AcquisitionChannel", "Readable"],
        custom_properties: %{},
        commands: [%{name: "get_data", result: data_info, argument: nil}],
        parameters:
          if(unit,
            do: [%{name: "value", datainfo: %{"type" => "double", "unit" => unit}}],
            else: []
          )
      }
    end

    test "resolves incremental and end-of-cycle 1D channels and rejects 2D, missing-t, and plain modules" do
      ctrl_inc =
        controller(%{"t" => "inc_t", "u" => "inc_u", "i" => "inc_i"})
        |> Map.put(:sec_node_id, "node-1")

      inc_t = buffered_channel("inc_t", "s")
      inc_u = buffered_channel("inc_u", "V")
      inc_i = buffered_channel("inc_i", "A")
      plain = mod("temp", ["Readable"])

      modules = [ctrl_inc, inc_t, inc_u, inc_i, plain]

      assert Acquisition.channel_source(inc_u, modules) == %{
               sec_node_id: "node-1",
               controller: "ctrl",
               role: "u",
               mode: :incremental,
               unit: "V"
             }

      assert Acquisition.channel_source(plain, modules) == nil

      # sources_by_module indexes all 1D channels
      by_mod = Acquisition.sources_by_module(modules)
      assert Map.keys(by_mod) |> Enum.sort() == ["inc_i", "inc_t", "inc_u"]

      assert Acquisition.xy_source_from_channels(by_mod["inc_u"], by_mod["inc_i"]) ==
               %{
                 sec_node_id: "node-1",
                 controller: "ctrl",
                 x_role: "u",
                 y_role: "i",
                 mode: :incremental
               }

      # end-of-cycle controller with a 2D channel
      ctrl_eoc =
        mod("ctrl2", ["AcquisitionController"], %{
          "acquisition_channels" => %{"t" => "eoc_t", "u" => "eoc_u", "img" => "eoc_img"}
        })
        |> Map.put(:sec_node_id, "node-1")

      eoc_t = eoc_channel("eoc_t", "s")
      eoc_u = eoc_channel("eoc_u", "V")
      eoc_img = eoc_channel("eoc_img", "cts", @matrix_2d)
      all_modules = [ctrl_inc, inc_t, inc_u, inc_i, ctrl_eoc, eoc_t, eoc_u, eoc_img]

      assert Acquisition.channel_source(eoc_u, all_modules) == %{
               sec_node_id: "node-1",
               controller: "ctrl2",
               role: "u",
               mode: :end_of_cycle,
               unit: "V"
             }

      # 2D matrix channel is rejected
      assert Acquisition.channel_source(eoc_img, all_modules) == nil

      # cross-controller pair is rejected
      by_mod = Acquisition.sources_by_module(all_modules)
      assert Acquisition.xy_source_from_channels(by_mod["inc_u"], by_mod["eoc_u"]) == nil

      # missing "t" channel on controller rejects all its channels
      ctrl_no_t =
        mod("ctrl3", ["AcquisitionController"], %{"acquisition_channels" => %{"u" => "u_only"}})
        |> Map.put(:sec_node_id, "node-1")

      u_only = eoc_channel("u_only", "V")
      assert Acquisition.channel_source(u_only, [ctrl_no_t, u_only]) == nil
    end

    test "a module of several controllers belongs to the first whose data can be plotted" do
      [no_time, first, second] =
        for {name, roles} <- [
              {"no_time", %{"u" => "u"}},
              {"first", %{"t" => "t", "volt" => "u"}},
              {"second", %{"t" => "t", "x" => "u"}}
            ] do
          mod(name, ["AcquisitionController"], %{"acquisition_channels" => roles})
        end

      u = eoc_channel("u", "V")
      modules = [no_time, first, second, eoc_channel("t", "s"), u]

      assert %{controller: "first", role: "volt"} = Acquisition.channel_source(u, modules)
      assert Acquisition.sources_by_module(modules)["u"] == Acquisition.channel_source(u, modules)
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
