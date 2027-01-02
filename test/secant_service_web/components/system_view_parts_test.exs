defmodule SecantServiceWeb.SystemViewPartsTest do
  @moduledoc """
  What the widgets of a system view show of a role that is there, there with
  the last values of a disconnected node, missing, or not there: rendered
  from a hand-built context, live and historical.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.Widgets

  @t 1_700_000_000.0
  @number %{"type" => "double", "unit" => "K"}
  @bool %{"type" => "bool"}
  @mode %{"type" => "enum", "members" => %{"off" => 0, "on" => 1, "auto" => 2}}
  @status %{
    "type" => "tuple",
    "members" => [
      %{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}},
      %{"type" => "string"}
    ]
  }

  # `heater` is there; the others each lack a role of their own kind
  @absent %{
    "extra" => :optional,
    "sensor" => :expected,
    "pump" => {:left, "SOTEX_pressure"},
    "control.power" => :optional,
    "control.temperature" => :expected,
    "lamp.current" => :optional,
    "lamp.voltage" => :optional
  }

  # every widget of one role
  @widgets [
    sv_value: %{param: "value"},
    sv_status: %{},
    sv_input: %{param: "value"},
    sv_toggle: %{param: "valve"},
    sv_choice: %{param: "mode"},
    sv_command: %{command: "stop"},
    sv_field: %{param: "value", path: ""},
    sv_plot: %{},
    sv_sparkline: %{},
    sv_svg_text: %{param: "value"},
    sv_svg_state: %{param: "valve", inner_block: []}
  ]

  defp heater do
    param = fn name, info, readonly ->
      %{id: "p-" <> name, name: name, datainfo: info, readonly: readonly}
    end

    %{
      id: "m1",
      name: "heater1",
      parameters: [
        param.("value", @number, true),
        param.("target", @number, false),
        param.("valve", @bool, false),
        param.("mode", @mode, false),
        param.("status", @status, true)
      ],
      commands: [%{name: "stop", argument: nil, datainfo: %{"type" => "command"}}]
    }
  end

  defp values do
    %{
      {"heater", "value"} => %{data_report: [4.2, %{t: @t}], datainfo: @number},
      {"heater", "target"} => %{data_report: [5.0, %{t: @t}], datainfo: @number},
      {"heater", "valve"} => %{data_report: [true, %{t: @t}], datainfo: @bool},
      {"heater", "mode"} => %{data_report: [1, %{t: @t}], datainfo: @mode},
      {"heater", "status"} => %{
        data_report: [[300, "ramping"], %{t: @t}],
        stat_code: "BUSY",
        stat_string: "ramping",
        stat_color: :busy,
        datainfo: @status
      }
    }
  end

  defp sys(overrides \\ []) do
    struct!(
      %Context{
        system: %{local_name: "slot1", system: "Slot", version: 0, description: nil},
        modules: %{"heater" => heater()},
        reads: %{"heater" => ~w(value target valve mode status)},
        commands: %{"heater" => ~w(stop)},
        values: values(),
        poll_intervals: %{"heater" => 1_000},
        writable?: true,
        node: %{host: "localhost", port: 10_800, uuid: "u1"},
        location: Context.location("u1", "slot1"),
        absent: @absent
      },
      overrides
    )
  end

  defp doc(name, assigns) when is_atom(name),
    do:
      Function.capture(Widgets, name, 1) |> render_component(assigns) |> LazyHTML.from_fragment()

  defp body(fun, sys), do: fun |> render_component(%{sys: sys}) |> LazyHTML.from_fragment()

  defp attrs(doc, selector, name), do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)
  defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()
  defp text(doc), do: doc |> LazyHTML.text() |> String.replace(~r/\s+/, " ") |> String.trim()

  # the tooltip: an attribute (of a display the text that the browser makes one
  # from), or in a drawing an element
  defp tooltip(doc) do
    attrs(doc, "[data-part]", "title") ++
      attrs(doc, "[data-part]", "data-base-title") ++
      (doc |> LazyHTML.query("[data-part] title") |> Enum.map(&LazyHTML.text/1))
  end

  describe "part_state/2" do
    test "of a role: there, disconnected, expected, left, optional" do
      assert Widgets.part_state(sys(), "heater") == :present
      assert Widgets.part_state(sys(writable?: false), "heater") == :offline
      assert Widgets.part_state(sys(offline: MapSet.new(["heater"])), "heater") == :offline
      assert Widgets.part_state(sys(), "sensor") == :missing
      assert Widgets.part_state(sys(), "pump") == :missing
      assert Widgets.part_state(sys(), "extra") == :absent
      # one the view does not declare at all
      assert Widgets.part_state(sys(), "nothing") == :absent
    end

    test "of a subsystem: by the roles under it" do
      assert Widgets.part_state(sys(), "control") == :missing
      assert Widgets.part_state(sys(), "lamp") == :absent

      # one role there is enough, whatever else is expected
      s = sys(modules: %{"heater" => heater(), "control.power" => heater()})
      assert Widgets.part_state(s, "control") == :present
      # `controller` is not under `control`
      s = sys(modules: %{"controller" => heater()})
      assert Widgets.part_state(s, "control") == :missing
    end

    test "is offline only when none of its roles has a connected node" do
      modules = %{"control.power" => heater(), "control.temperature" => heater()}
      one = sys(modules: modules, absent: %{}, offline: MapSet.new(["control.power"]))
      assert Widgets.part_state(one, "control") == :present
      assert Widgets.part_state(%{one | writable?: false}, "control") == :offline
    end

    test "of a recording: never offline, and missing by the same rule" do
      s = sys(mode: :historical, writable?: false)
      assert Widgets.part_state(s, "heater") == :present
      assert Widgets.part_state(s, "sensor") == :missing
      assert Widgets.part_state(s, "extra") == :absent
    end

    test "missing_roles/1 leaves out the optional ones" do
      assert Widgets.missing_roles(sys()) == ["control.temperature", "pump", "sensor"]
    end
  end

  describe "writable?/2" do
    test "needs the role to be there and its node to be connected" do
      assert Widgets.writable?(sys(), "heater")
      refute Widgets.writable?(sys(writable?: false), "heater")
      refute Widgets.writable?(sys(), "sensor")
    end

    test "tells the nodes of one system apart" do
      s = sys(modules: %{"heater" => heater(), "pump" => heater()}, offline: MapSet.new(["pump"]))
      assert s.writable?
      assert Widgets.writable?(s, "heater")
      refute Widgets.writable?(s, "pump")
      refute Widgets.offline?(s, "heater")
      assert Widgets.offline?(s, "pump")
    end

    test "is false in a historical view, where nothing is offline either" do
      s = sys(mode: :historical, writable?: true)
      refute Widgets.writable?(s, "heater")
      refute Widgets.offline?(%{s | writable?: false}, "heater")
    end
  end

  describe "a widget of an absent role" do
    for mode <- [:live, :historical], {name, assigns} <- @widgets do
      @assigns assigns
      test "#{name}, #{mode}: faint when optional, marked when expected or left" do
        s = sys(mode: unquote(mode), writable?: unquote(mode) == :live)
        render = fn role -> doc(unquote(name), Map.merge(@assigns, %{sys: s, role: role})) end

        absent = render.("extra")
        assert attrs(absent, "[data-part]", "data-part") == ["absent"]
        assert Enum.any?(tooltip(absent), &(&1 == "Optional part “extra” is not there"))
        refute text(absent) =~ "missing"
        assert count(absent, ".sv-part-mark") == 0

        missing = render.("sensor")
        assert attrs(missing, "[data-part]", "data-part") == ["missing"]
        assert count(missing, ".sv-part-mark") == 1
        assert [title | _] = tooltip(missing)
        assert title =~ "“sensor” is missing"

        assert title =~
                 if(unquote(mode) == :live, do: "no connected node", else: "this recording")

        left = render.("pump")
        assert attrs(left, "[data-part]", "data-part") == ["missing"]
        assert [title | _] = tooltip(left)
        assert title =~ "its node SOTEX_pressure has left"

        for d <- [absent, missing, left] do
          assert count(d, "[data-offline]") == 0
          assert count(d, "[data-status]") == 0
          assert count(d, "[data-ts-ms]") == 0
          assert count(d, "[phx-click]") == 0
          assert count(d, "input:not([type=hidden]):not([disabled])") == 0
          assert count(d, "button:not([disabled]), select:not([disabled])") == 0
          # nothing that would load readings
          assert count(d, "[data-phx-component], canvas, [phx-hook$=Plot]") == 0
        end
      end
    end

    test "in a run of several nodes, also before any was recorded" do
      s = sys(mode: :historical, writable?: false)
      s = %{s | node: %{host: "distributed", port: nil, uuid: "distributed"}, nodes: %{}}
      assert [title | _] = tooltip(doc(:sv_value, %{sys: s, role: "sensor", param: "value"}))
      assert title =~ "no node recorded by this time provides it"
    end

    test "a role that is there, or that the view does not declare, is no such part" do
      for {name, assigns} <- @widgets,
          name not in [:sv_plot, :sv_sparkline],
          role <- ["heater", "nothing"] do
        d = doc(name, Map.merge(assigns, %{sys: sys(), role: role}))
        assert count(d, "[data-part]") == 0, "#{name} #{role}"
      end

      assert text(doc(:sv_value, %{sys: sys(), role: "nothing", param: "value"})) == "missing"
    end

    test "an x–y plot is as absent as its axes, and keeps its place" do
      d = doc(:sv_xy_plot, %{sys: sys(), x: "heater", y: "extra"})
      assert attrs(d, "[data-part]", "data-part") == ["absent"]
      assert attrs(d, "[data-part]", "style") |> hd() =~ "260px"

      # that one axis is missing counts more
      d = doc(:sv_xy_plot, %{sys: sys(), x: "extra", y: "sensor"})
      assert attrs(d, "[data-part]", "data-part") == ["missing"]
      assert count(d, "[data-phx-component]") == 0
    end

    test "plots and trends keep their height" do
      d = doc(:sv_plot, %{sys: sys(), role: "extra", height: 180})
      assert attrs(d, "[data-part]", "style") |> hd() =~ "180px"
      d = doc(:sv_sparkline, %{sys: sys(), role: "extra", height: 40})
      assert attrs(d, "[data-part]", "style") |> hd() =~ "40px"
    end
  end

  describe "a widget of a disconnected node" do
    test "writing widgets name the session of their node, also in their id" do
      node = %{node_id: {~c"localhost", 1}, host: "localhost", port: 1, uuid: "u2"}

      for {name, assigns} <- @widgets, name in ~w(sv_input sv_toggle sv_choice sv_command)a do
        d = doc(name, Map.merge(assigns, %{sys: sys(nodes: %{"heater" => node}), role: "heater"}))

        named =
          attrs(d, "input[name=session]", "value") ++ attrs(d, "button", "phx-value-session")

        assert named == ["u2"], "#{name}"
        assert count(d, "[id*=-u2-]") > 0, "#{name}"
      end
    end

    test "an x–y plot is another one when one of its nodes changes" do
      id = fn uuid ->
        nodes = %{"heater" => %{uuid: "u2"}, "extra" => %{uuid: uuid}}
        Widgets.xy_plot_id(sys(nodes: nodes), "heater", {"extra", "value"})
      end

      assert id.("u3") == id.("u3")
      refute id.("u3") == id.("u4")
    end

    test "the id of a widget has no session of a role named like its parameter" do
      s = sys(nodes: %{"target" => %{uuid: "u2"}})
      refute Widgets.dom_id(s, [:i, "heater", "target"]) =~ "u2"
      assert Widgets.dom_id(s, ["target", "mover"]) =~ "u2"
    end

    test "commands and forms are marked, live only" do
      form = fn assigns ->
        ~H"""
        <Widgets.sv_form sys={@sys} role="heater" param="target">
          <Widgets.sv_field sys={@sys} role="heater" param="target" path="" />
        </Widgets.sv_form>
        """
      end

      command = fn s -> doc(:sv_command, %{sys: s, role: "heater", command: "stop"}) end

      for render <- [&body(form, &1), command] do
        assert count(render.(sys(writable?: false)), "button[data-offline][disabled]") == 1

        assert count(render.(sys(offline: MapSet.new(["heater"]))), "button[data-offline]") ==
                 1

        assert count(render.(sys()), "[data-offline]") == 0
        assert count(render.(sys(mode: :historical, writable?: false)), "[data-offline]") == 0
      end
    end

    test "an x–y plot is marked when the node of one axis is" do
      plot = fn s -> doc(:sv_xy_plot, %{sys: s, x: "heater", y: {"heater", "target"}}) end
      assert count(plot.(sys(offline: MapSet.new(["heater"]))), "[data-offline]") > 0
      assert count(plot.(sys()), "[data-offline]") == 0
    end

    test "an x–y plot is marked when the node that counts its runs is" do
      modules = %{"heater" => heater(), "run" => %{heater() | id: "m2", name: "run1"}}
      a = %{x: "heater", y: {"heater", "target"}, series: {"run", "mode"}}
      plot = fn s -> doc(:sv_xy_plot, Map.put(a, :sys, s)) end

      assert count(plot.(sys(modules: modules, offline: MapSet.new(["run"]))), "[data-offline]") >
               0

      assert count(plot.(sys(modules: modules)), "[data-offline]") == 0
    end

    test "a value both stale and disconnected shows the disconnected mark" do
      a = %{role: "heater", param: "value"}
      # with both, the browser marks it stale
      age = "[data-ts-ms][data-threshold-ms][data-readonly=true]"

      stale = doc(:sv_value, Map.put(a, :sys, sys()))
      assert count(stale, age) == 1
      assert count(stale, "[data-offline]") == 0

      for name <- [:sv_value, :sv_svg_text] do
        both = doc(name, Map.put(a, :sys, sys(writable?: false)))
        assert count(both, "[data-offline]" <> age) == 1
        assert text(both) =~ "4.2 K"
        title = attrs(both, "[data-offline]", "data-base-title")
        assert title == ["Node disconnected, last value"]
      end
    end

    test "a value icon tells it without colour" do
      d = doc(:sv_value, %{sys: sys(writable?: false), role: "heater", param: "value"})
      assert count(d, ".sv-offline-icon") == 1
    end
  end

  describe "sv_part" do
    defp part(sys, role, svg) do
      body(
        fn assigns ->
          assigns = assign(assigns, role: role, svg: svg)

          ~H"""
          <Widgets.sv_part sys={@sys} role={@role} svg={@svg}>
            <Widgets.sv_svg_text :if={@svg} sys={@sys} role={"#{@role}.temperature"} param="value" />
            <Widgets.sv_value :if={!@svg} sys={@sys} role={"#{@role}.temperature"} param="value" />
            <b>drawn</b>
          </Widgets.sv_part>
          """
        end,
        sys
      )
    end

    for {svg, tag} <- [{false, "div"}, {true, "g"}] do
      test "<#{tag}>: whole, faint, or missing with one mark of its own" do
        absent = sys(absent: %{"lamp.temperature" => :optional, "lamp.x" => :optional})
        d = part(absent, "lamp", unquote(svg))
        assert attrs(d, "#{unquote(tag)}.sv-part", "data-part") == ["absent"]
        assert count(d, ".sv-part-mark") == 0
        assert text(d) =~ "drawn"

        d = part(sys(), "control", unquote(svg))
        assert attrs(d, "#{unquote(tag)}.sv-part", "data-part") == ["missing"]
        # its own mark; the one inside is hidden by the stylesheet
        assert count(d, ".sv-part > .sv-part-mark") == 1
        assert count(d, ".sv-part [data-part] .sv-part-mark") == 1
        assert text(d) =~ "drawn"

        # one of its roles is there: drawn as it is, only the reading marked
        some = sys(modules: %{"heater" => heater(), "control.power" => heater()})
        d = part(some, "control", unquote(svg))
        assert attrs(d, "#{unquote(tag)}.sv-part", "data-part") == []
        assert count(d, ".sv-part > .sv-part-mark") == 0
        assert attrs(d, "[data-part]", "data-part") == ["missing"]
      end
    end

    test "a part of a disconnected node leaves the marks to its widgets" do
      s =
        sys(
          modules: %{"control.temperature" => heater()},
          reads: %{"control.temperature" => ["value"]},
          writable?: false
        )

      d = part(s, "control", false)
      assert attrs(d, ".sv-part", "data-part") == []
      assert count(d, "[data-offline]") == 1
    end

    test "the role is looked up under `at`" do
      d =
        body(
          fn assigns ->
            ~H"""
            <Widgets.sv_part sys={@sys} at="control" role="temperature">x</Widgets.sv_part>
            """
          end,
          sys()
        )

      assert attrs(d, ".sv-part", "data-part") == ["missing"]
      assert [title] = attrs(d, ".sv-part", "title")
      assert title =~ "control.temperature"
    end
  end

  describe "subsystem_path/2" do
    test "gives the page's addresses, with the time of a historical view" do
      live = sys(subsystems: %{"X" => "/systems/localhost:10800/mag5t_x"})
      assert Widgets.subsystem_path(live, "X") == "/systems/localhost:10800/mag5t_x"
      assert Widgets.subsystem_path(live, "heater") == nil

      past =
        sys(
          mode: :historical,
          at: 1_700_000_000_000,
          subsystems: %{"X" => "/browse/node/u1/systems/mag5t_x"}
        )

      assert "/browse/node/u1/systems/mag5t_x?at=" <> at = Widgets.subsystem_path(past, "X")
      assert URI.decode_www_form(at) =~ "2023-11-14T22:13:20"
      assert Widgets.subsystem_path(past, "heater") == nil
    end
  end
end
