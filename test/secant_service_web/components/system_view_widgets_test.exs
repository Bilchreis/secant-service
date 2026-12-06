defmodule SecantServiceWeb.SystemViewWidgetsTest do
  @moduledoc """
  The widgets of system view bodies, rendered from a hand-built context: what
  they show, when writing is disabled, the feedback on writes, the SVG
  widgets, untrusted text, and one body for live and recorded values.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.Widgets

  @bool %{"type" => "bool"}

  @value_info %{
    "type" => "struct",
    "members" => %{
      "valves" => %{"type" => "struct", "members" => %{"v1" => @bool, "v3" => @bool}},
      "pressure" => %{"type" => "double", "unit" => "mbar"}
    }
  }

  @status_info %{
    "type" => "tuple",
    "members" => [
      %{"type" => "enum", "members" => %{"IDLE" => 100, "BUSY" => 300}},
      %{"type" => "string"}
    ]
  }

  @mode_info %{"type" => "enum", "members" => %{"off" => 0, "on" => 1, "auto" => 2}}

  @gate_info %{"type" => "enum", "members" => %{"closed" => 0, "open" => 1}}

  defp param(name, datainfo, readonly \\ false),
    do: %{name: name, datainfo: datainfo, readonly: readonly}

  defp manifold do
    %{
      name: "manifold1",
      parameters: [
        param("value", @value_info),
        param("status", @status_info, true),
        param("mode", @mode_info),
        param("label", %{"type" => "string"}),
        param("valve", @bool),
        param("gate", @gate_info)
      ],
      commands: [
        %{name: "stop", argument: nil, datainfo: %{"type" => "command"}},
        %{name: "go", argument: %{"type" => "int"}, datainfo: %{"type" => "command"}}
      ]
    }
  end

  defp stored_values do
    %{
      {"manifold", "value"} => %{
        data_report: [%{"valves" => %{"v1" => false, "v3" => true}, "pressure" => 1.2}, %{t: 1.0}],
        datainfo: @value_info
      },
      {"manifold", "mode"} => %{data_report: [2, %{t: 1.0}], datainfo: @mode_info},
      {"manifold", "valve"} => %{data_report: [true, %{t: 1.0}], datainfo: @bool},
      {"manifold", "gate"} => %{data_report: [1, %{t: 1.0}], datainfo: @gate_info},
      {"manifold", "status"} => %{
        data_report: [[300, "ramping"], %{t: 1.0}],
        stat_code: "BUSY",
        stat_string: "ramping",
        stat_color: :busy,
        datainfo: @status_info
      }
    }
  end

  defp sys(overrides \\ []) do
    struct!(
      %Context{
        system: %{local_name: "gas1", system: "GasManifold", version: 0, description: nil},
        modules: %{"manifold" => manifold()},
        reads: %{"manifold" => ~w(value status mode label valve gate)},
        commands: %{"manifold" => ~w(stop go)},
        values: stored_values(),
        mode: :live,
        writable?: true,
        node: %{host: "localhost", port: 10_800, uuid: "u1"},
        location: Context.location("u1", "gas1")
      },
      overrides
    )
  end

  defp html(fun, assigns), do: render_component(fun, assigns)

  defp doc(fun, assigns), do: assigns |> then(&html(fun, &1)) |> LazyHTML.from_fragment()

  defp text_of(doc, selector),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()

  describe "form fields" do
    defp field(sys, path),
      do: doc(&Widgets.sv_field/1, %{sys: sys, role: "manifold", param: "value", path: path})

    defp selected(d), do: text_of(d, "option[selected]")

    test "a bool member is a select at its current value; a number a text field" do
      assert selected(field(sys(), "valves.v1")) == "false"

      d = field(sys(), "pressure")
      assert LazyHTML.attribute(LazyHTML.query(d, "input"), "placeholder") == ["1.2 mbar"]
    end

    test "a select with nothing to show as chosen shows —, never its first option" do
      no_value = Map.delete(stored_values(), {"manifold", "value"})
      assert selected(field(sys(values: no_value), "valves.v1")) == "—"

      # a draft left empty by a change of another field
      drafts = %{
        Widgets.field_target("manifold", "value", "valves.v1") => %{text: "", error: nil}
      }

      assert selected(field(sys(values: no_value, drafts: drafts), "valves.v1")) == "—"

      odd =
        put_in(stored_values(), [{"manifold", "value"}, :data_report], [
          %{"valves" => %{"v1" => 7, "v3" => true}, "pressure" => 1.2},
          %{t: 1.0}
        ])

      assert selected(field(sys(values: odd), "valves.v1")) == "—"
    end

    test "a member the datainfo does not have is disabled, so never sent" do
      d = field(sys(), "valves.v9")
      assert LazyHTML.attribute(LazyHTML.query(d, "input"), "disabled") == [""]
      assert LazyHTML.attribute(LazyHTML.query(d, "input"), "placeholder") == ["missing"]
    end

    test "a member the datainfo does not have is disabled while the value is an error, too" do
      errored =
        Map.put(stored_values(), {"manifold", "value"}, %{
          error_report: ["HardwareError", "broken", %{}],
          datainfo: @value_info
        })

      d = field(sys(values: errored), "valves.v9")
      assert LazyHTML.attribute(LazyHTML.query(d, "input"), "disabled") == [""]

      # a member it has stays writable
      assert LazyHTML.attribute(
               LazyHTML.query(field(sys(values: errored), "pressure"), "input"),
               "disabled"
             ) == []
    end

    test "disabled in a historical view" do
      d = field(sys(mode: :historical), "valves.v1")
      assert LazyHTML.attribute(LazyHTML.query(d, "select"), "disabled") == [""]
    end

    test "a form's state is its own, not that of a widget writing the same value" do
      writes = %{Widgets.target("manifold", "value", nil) => {:ok, "Accepted: input"}}

      out =
        html(
          fn assigns ->
            ~H"""
            <Widgets.sv_form sys={@sys} role="manifold" param="value">
              <Widgets.sv_field sys={@sys} role="manifold" param="value" path="pressure" />
            </Widgets.sv_form>
            """
          end,
          %{sys: sys(writes: writes)}
        )

      refute out =~ "Accepted: input"
      assert out =~ ~s(name="members[pressure]")
      # not replayed after a reconnect
      assert out =~ ~s(phx-auto-recover="ignore")
    end
  end

  describe "value" do
    test "a member with its unit" do
      out =
        html(&Widgets.sv_value/1, %{
          sys: sys(),
          role: "manifold",
          param: "value",
          path: "pressure"
        })

      assert out =~ "1.2 mbar"
    end

    test "an error the node reported" do
      values =
        Map.put(stored_values(), {"manifold", "value"}, %{
          error_report: ["HardwareError", "sensor broken", %{}],
          datainfo: @value_info
        })

      out =
        html(&Widgets.sv_value/1, %{
          sys: sys(values: values),
          role: "manifold",
          param: "value",
          path: "pressure"
        })

      assert out =~ "HardwareError: sensor broken"
      assert out =~ "text-error"
    end

    test "no value yet, a missing role and a path into a number" do
      no_value = Map.delete(stored_values(), {"manifold", "value"})
      a = %{sys: sys(values: no_value), role: "manifold", param: "value", path: "pressure"}
      assert html(&Widgets.sv_value/1, a) =~ "—"

      assert html(&Widgets.sv_value/1, %{sys: sys(), role: "power", param: "value"}) =~ "missing"

      assert html(&Widgets.sv_value/1, %{
               sys: sys(),
               role: "manifold",
               param: "value",
               path: "pressure.x"
             }) =~
               "missing"

      # a parameter the view does not declare
      reads = %{"manifold" => ["value"]}

      assert html(&Widgets.sv_value/1, %{sys: sys(reads: reads), role: "manifold", param: "mode"}) =~
               "missing"
    end
  end

  test "status shows its colour and text (Busy module)" do
    d = doc(&Widgets.sv_status/1, %{sys: sys(), role: "manifold"})
    assert d |> LazyHTML.query("[data-status=busy]") |> Enum.count() == 1
    assert text_of(d, "span span:last-child") == "ramping"
  end

  describe "writing widgets" do
    test "a choice offers the enum's members, the current one selected" do
      d = doc(&Widgets.sv_choice/1, %{sys: sys(), role: "manifold", param: "mode"})

      options =
        d |> LazyHTML.query("option") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

      assert options == ["off", "on", "auto"]
      assert text_of(d, "option[selected]") == "auto"

      # its change event is the write: a reconnect must not send it again
      assert d |> LazyHTML.query(~s(form[phx-auto-recover="ignore"])) |> Enum.count() == 1
      # a value the enum lacks: no member shown as chosen
      odd =
        Map.put(stored_values(), {"manifold", "mode"}, %{
          data_report: [7, %{t: 1.0}],
          datainfo: @mode_info
        })

      d = doc(&Widgets.sv_choice/1, %{sys: sys(values: odd), role: "manifold", param: "mode"})
      assert text_of(d, "option[selected]") == "—"
      assert d |> LazyHTML.query("option[selected][disabled]") |> Enum.count() == 1

      # an error reported: the members still come from the datainfo
      errored =
        Map.put(stored_values(), {"manifold", "mode"}, %{
          error_report: ["HardwareError", "stuck", %{}],
          datainfo: @mode_info
        })

      d = doc(&Widgets.sv_choice/1, %{sys: sys(values: errored), role: "manifold", param: "mode"})
      assert d |> LazyHTML.query("option") |> Enum.count() == 4
      assert text_of(d, "option[selected]") == "—"
    end

    test "a choice given options offers only those, in their order and under their labels" do
      texts = fn d ->
        d |> LazyHTML.query("option") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
      end

      # names the enum lacks are left out
      options = [{"auto", "Automatic"}, "off", "absent"]

      d =
        doc(&Widgets.sv_choice/1, %{sys: sys(), role: "manifold", param: "mode", options: options})

      assert texts.(d) == ["Automatic", "off"]
      assert text_of(d, "option[selected]") == "Automatic"
      assert d |> LazyHTML.query("option[disabled]") |> Enum.count() == 0
      assert d |> LazyHTML.query("select[disabled]") |> Enum.count() == 0

      # the current member is not offered: shown as chosen, by its name
      d =
        doc(&Widgets.sv_choice/1, %{sys: sys(), role: "manifold", param: "mode", options: ["off"]})

      assert texts.(d) == ["auto", "off"]
      assert text_of(d, "option[selected][disabled]") == "auto"

      # nothing to offer: the current member alone, and nothing to choose
      d = doc(&Widgets.sv_choice/1, %{sys: sys(), role: "manifold", param: "mode", options: []})
      assert texts.(d) == ["auto"]
      assert d |> LazyHTML.query("select[disabled]") |> Enum.count() == 1
    end

    test "a command with an argument has a field, one without has none" do
      assert html(&Widgets.sv_command/1, %{sys: sys(), role: "manifold", command: "go"}) =~
               ~s(name="arg")

      refute html(&Widgets.sv_command/1, %{sys: sys(), role: "manifold", command: "stop"}) =~
               ~s(name="arg")

      # not declared
      assert html(&Widgets.sv_command/1, %{
               sys: sys(commands: %{}),
               role: "manifold",
               command: "stop"
             }) =~
               "(missing)"
    end

    test "stop is red, go green and any other command primary" do
      s = sys(commands: %{"manifold" => ~w(stop go hold _purge)})
      tones = ~w(btn-error btn-success btn-primary btn-neutral)

      for {command, tone} <- [
            {"stop", "btn-error"},
            {"go", "btn-success"},
            {"hold", "btn-primary"},
            {"_purge", "btn-primary"}
          ] do
        [class] =
          doc(&Widgets.sv_command/1, %{sys: s, role: "manifold", command: command})
          |> LazyHTML.query("button")
          |> LazyHTML.attribute("class")

        assert Enum.filter(String.split(class), &(&1 in tones)) == [tone]
      end
    end

    test "disabled in a historical view, while disconnected and for read-only parameters" do
      a = %{role: "manifold", param: "valve"}

      for s <- [sys(mode: :historical), sys(writable?: false)] do
        assert html(&Widgets.sv_toggle/1, Map.put(a, :sys, s)) =~ "disabled"

        assert html(&Widgets.sv_input/1, %{sys: s, role: "manifold", param: "label"}) =~
                 "disabled"

        assert html(&Widgets.sv_command/1, %{sys: s, role: "manifold", command: "stop"}) =~
                 "disabled"
      end

      refute html(&Widgets.sv_toggle/1, Map.put(a, :sys, sys())) =~ "disabled"
      # status is read-only; a toggle on it never writes
      d = doc(&Widgets.sv_input/1, %{sys: sys(), role: "manifold", param: "status"})
      assert d |> LazyHTML.query("input[name=value][disabled]") |> Enum.count() == 1
    end

    test "a toggle sends the other state" do
      d =
        doc(&Widgets.sv_toggle/1, %{
          sys: sys(),
          role: "manifold",
          param: "value",
          path: "valves.v3"
        })

      # the button's own value is what LiveView sends with the click
      [switch] = d |> LazyHTML.query("button[role=switch]") |> Enum.to_list()
      assert LazyHTML.attribute(switch, "value") == ["false"]
      assert LazyHTML.attribute(switch, "phx-value-path") == ["valves.v3"]
      assert LazyHTML.attribute(switch, "aria-checked") == ["true"]
      assert d |> LazyHTML.query("input[type=checkbox]") |> Enum.count() == 0
    end

    test "pending, accepted and error feedback" do
      t = Widgets.target("manifold", "label", nil)
      a = %{role: "manifold", param: "label"}

      pending =
        html(&Widgets.sv_input/1, Map.put(a, :sys, sys(writes: %{t => {:pending, make_ref()}})))

      assert pending =~ "loading"

      ok = html(&Widgets.sv_input/1, Map.put(a, :sys, sys(writes: %{t => {:ok, "Accepted: x"}})))
      assert ok =~ "Accepted: x"

      error =
        html(&Widgets.sv_input/1, Map.put(a, :sys, sys(writes: %{t => {:error, "NoSuchModule"}})))

      assert error =~ "NoSuchModule"
      assert error =~ "text-error"
    end

    test "a draft is rendered back, with its validation error" do
      t = Widgets.target("manifold", "label", nil)
      drafts = %{t => %{text: "typed", error: "Too long"}}
      d = doc(&Widgets.sv_input/1, %{sys: sys(drafts: drafts), role: "manifold", param: "label"})
      [field] = d |> LazyHTML.query("input[name=value]") |> Enum.to_list()
      assert LazyHTML.attribute(field, "value") == ["typed"]

      assert html(&Widgets.sv_input/1, %{
               sys: sys(drafts: drafts),
               role: "manifold",
               param: "label"
             }) =~
               "Too long"
    end
  end

  describe "SVG" do
    test "a state group follows the value" do
      assigns = %{sys: sys()}

      on =
        rendered_to_string(~H"""
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="value" path="valves.v3">
          <circle r="4" />
        </Widgets.sv_svg_state>
        """)

      assert on =~ ~s(data-state="on")
      assert on =~ ~s(data-on="true")
      assert on =~ ~s(phx-click="sv_write")
      assert on =~ ~s(phx-value-value="false")

      status =
        rendered_to_string(~H"""
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="status"><rect /></Widgets.sv_svg_state>
        """)

      assert status =~ ~s(data-state="busy")
      refute status =~ "data-on"
      refute status =~ "phx-click"

      open =
        rendered_to_string(~H"""
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="gate"><rect /></Widgets.sv_svg_state>
        """)

      assert open =~ ~s(data-state="open")
      assert open =~ ~s(data-on="true")
      assert open =~ ~s(phx-value-value="0")

      assigns = %{sys: sys(mode: :historical)}

      off =
        rendered_to_string(~H"""
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="value" path="valves.v1">
          <rect />
        </Widgets.sv_svg_state>
        """)

      assert off =~ ~s(data-state="off")
      refute off =~ "phx-click"
    end
  end

  describe "change tracking" do
    # the parts a widget re-sends when `sys` changed from `old` to `new`:
    # LiveView keeps the previous `sys` in `__changed__`
    defp sent(fun, old, new, attrs) do
      %{__changed__: %{sys: old}, sys: new, key: nil, class: nil, rest: %{}}
      |> Map.merge(attrs)
      |> fun.()
      |> then(& &1.dynamic.(true))
      |> Enum.reject(&is_nil/1)
    end

    defp with_value(sys, key, report) do
      %{sys | values: Map.update!(sys.values, key, &%{&1 | data_report: report})}
    end

    test "a widget whose value did not change re-sends nothing" do
      old = sys()
      new = with_value(old, {"manifold", "valve"}, [false, %{t: 2.0}])

      attrs = %{role: "manifold", param: "value", path: "pressure"}
      assert sent(&Widgets.sv_value/1, old, new, attrs) == []

      attrs = %{role: "manifold", param: "value", path: "valves.v3", inner_block: []}
      assert sent(&Widgets.sv_svg_state/1, old, new, attrs) == []

      attrs = %{role: "manifold", param: "value", path: "pressure", label: "Set"}
      assert sent(&Widgets.sv_input/1, old, new, attrs) == []
    end

    test "a widget whose value changed re-sends it" do
      old = sys()

      new =
        with_value(old, {"manifold", "value"}, [
          %{"valves" => %{"v1" => false, "v3" => true}, "pressure" => 2.5},
          %{t: 2.0}
        ])

      sent =
        sent(&Widgets.sv_value/1, old, new, %{role: "manifold", param: "value", path: "pressure"})

      assert Enum.any?(sent, &(&1 == "2.5 mbar"))
    end

    test "the first render and a change of another attribute send everything" do
      assigns = %{
        __changed__: nil,
        sys: sys(),
        role: "manifold",
        param: "value",
        path: "pressure"
      }

      assert Widgets.derive(assigns, fn _ -> %{shown: 1} end).__changed__ == nil

      assigns = %{assigns | __changed__: %{sys: sys(), path: true}}
      assert %{shown: true} = Widgets.derive(assigns, fn _ -> %{shown: 1} end).__changed__
    end

    test "a view body gets the page's change tracking of sys only" do
      sys = sys()

      assert %{__changed__: nil} =
               SecantServiceWeb.SystemView.body_assigns(%{__changed__: nil, sys: sys})

      assert %{__changed__: %{sys: ^sys}} =
               SecantServiceWeb.SystemView.body_assigns(%{
                 __changed__: %{sys: sys, body: true},
                 sys: sys,
                 body: nil
               })
    end
  end

  describe "derive/3" do
    defp tracked(changed),
      do: %{__changed__: changed, sys: sys(), role: "manifold", label: "x"}

    defp shown_of(sys), do: %{shown: Widgets.lookup(sys, "manifold", "valve")}

    test "another attribute changing marks nothing derived changed" do
      derived = Widgets.derive(tracked(%{label: true}), [:role], &shown_of(&1.sys))
      refute Map.has_key?(derived.__changed__, :shown)
      assert derived.shown == {:ok, true, @bool}
    end

    test "an attribute the function reads marks everything derived changed" do
      derived = Widgets.derive(tracked(%{role: true}), [:role], &shown_of(&1.sys))
      assert %{shown: true} = derived.__changed__
    end

    test "sys changing marks only the values that came out different" do
      old = sys()
      same = %{old | writes: %{x: 1}}
      derived = Widgets.derive(%{tracked(%{sys: old}) | sys: same}, [:role], &shown_of(&1.sys))
      refute Map.has_key?(derived.__changed__, :shown)

      changed = %{old | values: Map.delete(old.values, {"manifold", "valve"})}

      derived =
        Widgets.derive(
          %{tracked(%{sys: old, label: true}) | sys: changed},
          [:role],
          &shown_of(&1.sys)
        )

      assert %{shown: true} = derived.__changed__
    end

    test "the first render marks everything" do
      assert Widgets.derive(tracked(nil), [:role], &shown_of(&1.sys)).__changed__ == nil
    end
  end

  describe "panels of subsystems" do
    # the system has the manifold as role "manifold" of subsystem "line"
    defp sub_sys(overrides \\ []) do
      base = sys(overrides)

      %{
        base
        | modules: %{"line.manifold" => manifold()},
          reads: %{"line.manifold" => base.reads["manifold"]},
          commands: %{"line.manifold" => base.commands["manifold"]},
          values: Map.new(base.values, fn {{"manifold", p}, v} -> {{"line.manifold", p}, v} end)
      }
    end

    test "widgets look up their role under `at` and send its role path" do
      assigns = %{sys: sub_sys()}

      doc =
        rendered_to_string(~H"""
        <Widgets.sv_value sys={@sys} at="line" role="manifold" param="value" path="pressure" />
        <Widgets.sv_status sys={@sys} at="line" role="manifold" />
        <Widgets.sv_input sys={@sys} at="line" role="manifold" param="mode" />
        <Widgets.sv_command sys={@sys} at="line" role="manifold" command="stop" />
        """)
        |> LazyHTML.from_fragment()

      assert doc |> LazyHTML.query("span.font-mono") |> LazyHTML.text() =~ "1.2 mbar"
      assert doc |> LazyHTML.query("[data-status]") |> LazyHTML.text() =~ "ramping"

      assert doc |> LazyHTML.query(~s(input[name="role"])) |> LazyHTML.attribute("value") ==
               ["line.manifold", "line.manifold"]

      refute LazyHTML.text(doc) =~ "missing"
    end

    test "writing widgets, forms and plots under `at` name the whole role path" do
      assigns = %{sys: sub_sys()}

      doc =
        rendered_to_string(~H"""
        <Widgets.sv_choice sys={@sys} at="line" role="manifold" param="mode" />
        <Widgets.sv_command sys={@sys} at="line" role="manifold" command="go" />
        <Widgets.sv_form sys={@sys} at="line" role="manifold" param="value">
          <Widgets.sv_field sys={@sys} at="line" role="manifold" param="value" path="pressure" />
        </Widgets.sv_form>
        <Widgets.sv_plot sys={@sys} at="line" role="absent" />
        """)
        |> LazyHTML.from_fragment()

      assert doc |> LazyHTML.query(~s(input[name="role"])) |> LazyHTML.attribute("value") ==
               ["line.manifold", "line.manifold", "line.manifold"]

      assert doc
             |> LazyHTML.query(~s(input[name="members[pressure]"]))
             |> LazyHTML.attribute("placeholder") ==
               ["1.2 mbar"]

      plot_id = Widgets.plot_id("u1", "line.absent")

      assert doc |> LazyHTML.query("#" <> plot_id) |> LazyHTML.text() =~
               "No plot for line.absent"

      refute LazyHTML.text(doc) =~ "missing"
    end

    test "SystemView.at/2, optional/1 and merge/1 compose declarations" do
      alias SecantServiceWeb.SystemView

      part = %{required: %{"flow" => ["value"]}, optional: %{}, commands: %{"flow" => ["stop"]}}
      assert SystemView.at(part, nil) == part

      assert %{required: %{"mfc_1.flow" => ["value"]}, commands: %{"mfc_1.flow" => ["stop"]}} =
               SystemView.at(part, "mfc_1")

      assert %{required: %{}, optional: %{"flow" => ["value"]}} = SystemView.optional(part)

      assert SystemView.merge([part, %{required: %{"flow" => ["value", "target"]}}]) == %{
               required: %{"flow" => ["value", "target"]},
               optional: %{},
               commands: %{"flow" => ["stop"]}
             }

      assert SystemView.role_path(nil, "flow") == "flow"
      assert SystemView.role_path("mfc_1", "flow") == "mfc_1.flow"
    end

    # a panel as a definition writes it: rows of widgets under `at`, rendered
    # twice through LiveView's diff engine as the page renders a body
    defmodule Panel do
      use Phoenix.Component

      alias SecantServiceWeb.SystemView
      alias SecantServiceWeb.SystemView.Widgets

      def page(assigns) do
        ~H"""
        <section><.body_of body={@body} sys={@sys} /></section>
        """
      end

      def body_of(assigns) do
        ~H"""
        {@body.(SystemView.body_assigns(assigns))}
        """
      end

      def body(assigns) do
        ~H"""
        <.panel :for={n <- 1..10} sys={@sys} at={"line_#{n}"} />
        """
      end

      attr :sys, :map, required: true
      attr :at, :string, required: true

      def panel(assigns) do
        ~H"""
        <div class="row">
          <span>{@at}</span>
          <Widgets.sv_value
            sys={@sys}
            at={@at}
            role="manifold"
            param="value"
            path="pressure"
            digits={2}
            width={10}
          />
          <Widgets.sv_status sys={@sys} at={@at} role="manifold" width={20} />
          <Widgets.sv_toggle sys={@sys} at={@at} role="manifold" param="valve" />
          <Widgets.sv_input sys={@sys} at={@at} role="manifold" param="mode" />
        </div>
        """
      end
    end

    test "a value update through a panel under `at` sends only that value" do
      alias Phoenix.LiveView.Diff

      base = sys()
      roles = for n <- 1..10, do: "line_#{n}.manifold"

      old = %{
        base
        | modules: Map.new(roles, &{&1, manifold()}),
          reads: Map.new(roles, &{&1, base.reads["manifold"]}),
          values:
            for(role <- roles, {{"manifold", p}, v} <- base.values, into: %{}, do: {{role, p}, v})
      }

      key = {"line_3.manifold", "value"}

      new = %{
        old
        | values:
            Map.update!(old.values, key, fn v ->
              %{
                v
                | data_report: [
                    %{"valves" => %{"v1" => false, "v3" => true}, "pressure" => 7.5},
                    %{t: 2.0}
                  ]
              }
            end)
      }

      socket = %Phoenix.LiveView.Socket{}
      body = &Panel.body/1

      {first, prints, components} =
        Diff.render(
          socket,
          Panel.page(%{__changed__: nil, body: body, sys: old}),
          Diff.new_fingerprints(),
          Diff.new_components()
        )

      # as the page renders: the body fetched again, sys changed with the old kept
      {update, _prints, _components} =
        Diff.render(
          socket,
          Panel.page(%{__changed__: %{sys: old, body: true}, body: body, sys: new}),
          prints,
          components
        )

      update = Jason.encode!(update)
      assert update =~ "7.50 mbar"
      assert byte_size(update) < 300
      assert byte_size(Jason.encode!(first)) > 20 * byte_size(update)
    end
  end

  describe "readouts" do
    test "a number with fixed decimals in a least width" do
      doc =
        doc(&Widgets.sv_value/1, %{
          sys: sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          digits: 3,
          width: 12
        })

      [span] = doc |> LazyHTML.query("span") |> Enum.to_list()
      assert LazyHTML.text(span) |> String.trim() == "1.200 mbar"
      assert LazyHTML.attribute(span, "style") == ["min-width: 12ch"]

      no_unit =
        doc(&Widgets.sv_value/1, %{
          sys: sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          digits: 1,
          unit: false
        })

      assert text_of(no_unit, "span") == "1.2"
    end

    test "digits apply to numbers only: an enum keeps its name" do
      doc = doc(&Widgets.sv_value/1, %{sys: sys(), role: "manifold", param: "mode", digits: 2})
      assert text_of(doc, "span") == "auto"
    end

    test "a double the node sent without a fraction still shows its decimals" do
      values =
        Map.update!(stored_values(), {"manifold", "value"}, fn v ->
          %{
            v
            | data_report: [%{"valves" => %{"v1" => false, "v3" => true}, "pressure" => 3}, %{}]
          }
        end)

      doc =
        doc(&Widgets.sv_value/1, %{
          sys: sys(values: values),
          role: "manifold",
          param: "value",
          path: "pressure",
          digits: 2
        })

      assert text_of(doc, "span") == "3.00 mbar"
    end

    test "a double sent as an integer too large for a float is shown as it is" do
      huge = Integer.pow(10, 400)

      values =
        Map.update!(stored_values(), {"manifold", "value"}, fn v ->
          %{
            v
            | data_report: [
                %{"valves" => %{"v1" => false, "v3" => true}, "pressure" => huge},
                %{}
              ]
          }
        end)

      html =
        html(&Widgets.sv_value/1, %{
          sys: sys(values: values),
          role: "manifold",
          param: "value",
          path: "pressure",
          digits: 2
        })

      assert html =~ Integer.to_string(huge)
    end

    test "digits out of range never fail the view" do
      for digits <- [-1, 300] do
        assert html(&Widgets.sv_value/1, %{
                 sys: sys(),
                 role: "manifold",
                 param: "value",
                 path: "pressure",
                 digits: digits
               }) =~ "mbar"
      end
    end

    test "format_number/2: exponent notation outside 0.001…100000, at any digits" do
      assert Widgets.format_number(1.26, 1) == "1.3"
      assert Widgets.format_number(123_456.0, 0) == "1.2e+5"
      assert Widgets.format_number(0.0001234, 2) == "1.23e-4"
      assert Widgets.format_number(0.0, 2) == "0.00"
      assert Widgets.format_number(42, 3) == "42"
    end

    test "an empty string shows `blank`" do
      values = Map.put(stored_values(), {"manifold", "label"}, %{data_report: ["", %{}]})

      assert html(&Widgets.sv_value/1, %{
               sys: sys(values: values),
               role: "manifold",
               param: "label",
               blank: "empty"
             }) =~ ~r/text-muted[^>]*>\s*empty/
    end

    test "a status in a fixed width has its whole text as tooltip" do
      doc = doc(&Widgets.sv_status/1, %{sys: sys(), role: "manifold", width: 20})
      [span] = doc |> LazyHTML.query("[data-status]") |> Enum.to_list()
      assert LazyHTML.attribute(span, "style") == ["width: 20ch"]
      assert LazyHTML.attribute(span, "title") == ["ramping"]
    end
  end

  test "fields and selects have an accessible name, by default their role path, parameter and member" do
    input =
      doc(&Widgets.sv_input/1, %{sys: sys(), role: "manifold", param: "value", path: "pressure"})

    assert input |> LazyHTML.query("input[name=value]") |> LazyHTML.attribute("aria-label") == [
             "manifold value pressure"
           ]

    named =
      doc(&Widgets.sv_input/1, %{sys: sys(), role: "manifold", param: "mode", field_label: "Mode"})

    assert named |> LazyHTML.query("input[name=value]") |> LazyHTML.attribute("aria-label") == [
             "Mode"
           ]

    choice = doc(&Widgets.sv_choice/1, %{sys: sys(), role: "manifold", param: "mode"})

    assert choice |> LazyHTML.query("select") |> LazyHTML.attribute("aria-label") == [
             "manifold mode"
           ]
  end

  test "in a fixed width an error shows its class, the whole error as tooltip" do
    values =
      Map.put(stored_values(), {"manifold", "mode"}, %{
        error_report: ["HardwareError", "valve stuck", %{}]
      })

    [span] =
      doc(&Widgets.sv_value/1, %{
        sys: sys(values: values),
        role: "manifold",
        param: "mode",
        width: 8
      })
      |> LazyHTML.query("span")
      |> Enum.to_list()

    assert LazyHTML.text(span) |> String.trim() == "HardwareError"
    assert LazyHTML.attribute(span, "title") == ["HardwareError: valve stuck"]
  end

  test "an attribute the value depends on changing re-renders it, sys unchanged" do
    sys = sys()

    sent =
      %{
        __changed__: %{digits: true},
        sys: sys,
        role: "manifold",
        param: "value",
        path: "pressure",
        digits: 3,
        key: nil,
        class: nil
      }
      |> Widgets.sv_value()
      |> then(& &1.dynamic.(true))

    assert "1.200 mbar" in sent
  end

  test "a toggle without a label is described by its state; feedback has its full text as tooltip" do
    target = Widgets.target("manifold", "valve", nil)
    sys = sys(writes: %{target => {:error, "Rejected by node: a long reason"}})
    toggle = doc(&Widgets.sv_toggle/1, %{sys: sys, role: "manifold", param: "valve"})
    [button] = toggle |> LazyHTML.query("button[role=switch]") |> Enum.to_list()
    [described] = LazyHTML.attribute(button, "aria-describedby")

    assert toggle |> LazyHTML.query("#" <> described) |> LazyHTML.text() |> String.trim() ==
             "true"

    assert toggle |> LazyHTML.query(".sv-feedback") |> LazyHTML.attribute("title") ==
             ["Rejected by node: a long reason"]
  end

  test "an empty label is no label: the default name and the state text" do
    toggle = doc(&Widgets.sv_toggle/1, %{sys: sys(), role: "manifold", param: "valve", label: ""})

    assert toggle |> LazyHTML.query("button[role=switch]") |> LazyHTML.attribute("aria-label") ==
             ["manifold valve"]

    assert toggle |> LazyHTML.query("label") |> Enum.to_list() == []
  end

  test "format_number/2 never raises on digits out of range" do
    assert Widgets.format_number(1.5, 300) == "1.500000000000000"
    assert Widgets.format_number(1.5, -2) == "2"
  end

  test "an empty at is the system itself" do
    assert SecantServiceWeb.SystemView.role_path("", "flow") == "flow"
  end

  test "writing toggles and SVG groups have a name of their own" do
    toggle = doc(&Widgets.sv_toggle/1, %{sys: sys(), role: "manifold", param: "valve"})

    assert toggle |> LazyHTML.query("button[role=switch]") |> LazyHTML.attribute("aria-label") ==
             ["manifold valve"]

    assigns = %{sys: sys()}

    g =
      rendered_to_string(~H"""
      <svg>
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="value" path="valves.v3" label="V3">
          <rect class="sv-shape" />
        </Widgets.sv_svg_state>
      </svg>
      """)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("g")

    assert LazyHTML.attribute(g, "aria-label") == ["V3"]
  end

  describe "SVG writes" do
    defp svg_state(sys) do
      assigns = %{sys: sys}

      rendered_to_string(~H"""
      <svg>
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="valve">
          <rect class="sv-shape" />
        </Widgets.sv_svg_state>
      </svg>
      """)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("g")
    end

    test "a writable group can be focused and toggled with Enter" do
      g = svg_state(sys())
      assert LazyHTML.attribute(g, "tabindex") == ["0"]
      assert LazyHTML.attribute(g, "phx-keydown") == ["sv_write"]
      assert LazyHTML.attribute(g, "phx-key") == ["Enter"]
      assert LazyHTML.attribute(g, "aria-pressed") == ["true"]
    end

    test "a pending write blocks clicks; a rejected one shows its error" do
      target = Widgets.target("manifold", "valve", nil)

      g = svg_state(sys(writes: %{target => {:pending, make_ref()}}))
      assert LazyHTML.attribute(g, "data-write") == ["pending"]
      assert LazyHTML.attribute(g, "phx-click") == []

      g = svg_state(sys(writes: %{target => {:error, "Rejected by node: nope"}}))
      assert LazyHTML.attribute(g, "data-write") == ["error"]
      assert g |> LazyHTML.query("title") |> LazyHTML.text() == "Rejected by node: nope"
    end

    test "an SVG text takes a class" do
      assigns = %{sys: sys()}

      html =
        rendered_to_string(~H"""
        <Widgets.sv_svg_text sys={@sys} role="manifold" param="valve" class="text-xs" x="1" />
        """)

      assert [_] = Regex.scan(~r/class=/, html)
      assert html =~ "text-xs"
    end
  end

  test "values and errors that do not fit their datainfo are shown, never raised" do
    values =
      stored_values()
      # an object where a double belongs, as a node can send and a recording keeps
      |> Map.put({"manifold", "value"}, %{
        data_report: [%{"valves" => %{"v1" => false}, "pressure" => %{"x" => 1}}, %{t: 1.0}],
        datainfo: @value_info
      })
      |> Map.put({"manifold", "mode"}, %{
        data_report: [%{"x" => 1}, %{t: 1.0}],
        datainfo: @mode_info
      })
      |> Map.put({"manifold", "status"}, %{
        error_report: ["RangeError", %{"x" => 1}, %{}],
        datainfo: @status_info
      })

    sys = sys(values: values)

    assert html(&Widgets.sv_value/1, %{
             sys: sys,
             role: "manifold",
             param: "value",
             path: "pressure"
           }) =~
             "invalid"

    assert html(&Widgets.sv_input/1, %{
             sys: sys,
             role: "manifold",
             param: "value",
             path: "pressure"
           }) =~
             "invalid"

    assert html(&Widgets.sv_status/1, %{sys: sys, role: "manifold"}) =~ "RangeError"

    # a valid status code with an object for its text
    odd_status =
      Map.put(values, {"manifold", "status"}, %{
        data_report: [[100, %{"x" => 1}], %{t: 1.0}],
        stat_color: :idle,
        stat_string: %{"x" => 1},
        datainfo: @status_info
      })

    assert html(&Widgets.sv_status/1, %{sys: sys(values: odd_status), role: "manifold"}) =~
             "&quot;x&quot;"

    assigns = %{sys: sys}

    assert rendered_to_string(~H"""
           <Widgets.sv_svg_state sys={@sys} role="manifold" param="mode"><rect /></Widgets.sv_svg_state>
           """) =~ ~s(data-state="invalid")
  end

  test "text from the node is never markup, in HTML and SVG" do
    values =
      Map.put(stored_values(), {"manifold", "label"}, %{
        data_report: ["<b>x</b>", %{t: 1.0}],
        datainfo: %{"type" => "string"}
      })

    a = %{sys: sys(values: values), role: "manifold", param: "label"}

    for fun <- [&Widgets.sv_value/1, &Widgets.sv_svg_text/1] do
      out = html(fun, a)
      refute out =~ "<b>"
      assert out =~ "&lt;b&gt;x&lt;/b&gt;"
    end
  end

  test "ids stay distinct for targets that differ only in separators" do
    s = sys()
    refute Widgets.dom_id(s, [:v, "a.b", "c"]) == Widgets.dom_id(s, [:v, "a", "b.c"])
    refute Widgets.dom_id(s, [:v, "a:b", "c"]) == Widgets.dom_id(s, [:v, "a.b", "c"])
    refute Widgets.dom_id(s, [:v, "a", "b"]) == Widgets.dom_id(s, [:v, "a", "b"], "2")
    assert Widgets.dom_id(s, [:v, "a.b", "c"]) =~ ~r/\A[A-Za-z0-9-]+\z/
  end

  test "one body renders live and recorded values alike" do
    live = %{
      {"manifold", "value"} => %{
        data_report: [%{valves: %{v1: false, v3: true}, pressure: 1.2}, %{t: 1.0}],
        datainfo: @value_info
      }
    }

    stored = Map.take(stored_values(), [{"manifold", "value"}])

    body = fn assigns ->
      ~H"""
      <div>
        <Widgets.sv_value sys={@sys} role="manifold" param="value" path="pressure" />
        <Widgets.sv_value sys={@sys} role="manifold" param="value" path="valves.v3" />
        <Widgets.sv_svg_state sys={@sys} role="manifold" param="value" path="valves.v3">
          <rect />
        </Widgets.sv_svg_state>
      </div>
      """
    end

    assert html(body, %{sys: sys(values: live)}) == html(body, %{sys: sys(values: stored)})
  end
end
