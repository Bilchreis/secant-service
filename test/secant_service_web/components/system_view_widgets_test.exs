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
