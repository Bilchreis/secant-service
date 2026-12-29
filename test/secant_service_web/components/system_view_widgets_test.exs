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

  describe "while the node is disconnected" do
    defp offline?(fun, sys, assigns) do
      doc(fun, Map.merge(%{sys: sys, role: "manifold"}, assigns))
      |> LazyHTML.query("[data-offline]")
      |> Enum.any?()
    end

    test "every widget marks its last value; in a historical view by the time shown" do
      widgets = [
        {&Widgets.sv_value/1, %{param: "value", path: "pressure"}},
        {&Widgets.sv_status/1, %{}},
        {&Widgets.sv_input/1, %{param: "label"}},
        {&Widgets.sv_toggle/1, %{param: "valve"}},
        {&Widgets.sv_choice/1, %{param: "mode"}},
        {&Widgets.sv_field/1, %{param: "value", path: "pressure"}},
        {&Widgets.sv_field/1, %{param: "value", path: "valves.v1"}},
        {&Widgets.sv_svg_text/1, %{param: "value", path: "pressure"}},
        {&Widgets.sv_svg_state/1, %{param: "valve", inner_block: []}}
      ]

      for {fun, assigns} <- widgets do
        assert offline?(fun, sys(writable?: false), assigns), inspect(fun)
        # the node of this role, in a system over several nodes
        assert offline?(fun, sys(offline: MapSet.new(["manifold"])), assigns), inspect(fun)
        refute offline?(fun, sys(offline: MapSet.new(["other"])), assigns), inspect(fun)
        refute offline?(fun, sys(mode: :historical, writable?: false), assigns), inspect(fun)
        past = sys(mode: :historical, writable?: false, offline: MapSet.new(["manifold"]))
        assert offline?(fun, past, assigns), inspect(fun)
        refute offline?(fun, %{past | offline: MapSet.new(["other"])}, assigns), inspect(fun)
      end
    end

    test "the value stays, with a tooltip; a status loses its colour" do
      s = sys(writable?: false)
      a = %{sys: s, role: "manifold", param: "value", path: "pressure"}
      d = doc(&Widgets.sv_value/1, a)
      assert text_of(d, "[data-offline]") =~ "1.2"
      assert [title] = d |> LazyHTML.query("[data-offline]") |> LazyHTML.attribute("title")
      assert title =~ "Node disconnected"

      past = sys(mode: :historical, writable?: false, offline: MapSet.new(["manifold"]))
      d = doc(&Widgets.sv_value/1, %{a | sys: past})
      assert [title] = d |> LazyHTML.query("[data-offline]") |> LazyHTML.attribute("title")
      assert title =~ "not recorded at this time"
      refute title =~ "disconnected"

      d = doc(&Widgets.sv_status/1, %{sys: s, role: "manifold"})
      assert text_of(d, "[data-offline]") =~ "ramping"
      assert d |> LazyHTML.query("[data-status]") |> Enum.empty?()
    end

    test "a role that is not there is missing, not offline" do
      a = %{param: "value", role: "gone"}
      refute offline?(&Widgets.sv_value/1, sys(writable?: false), a)
    end
  end

  test "while the system is locked every control is disabled and says so, but for stop" do
    s = sys(locked?: true)

    for {fun, assigns} <- [
          {&Widgets.sv_input/1, %{param: "label"}},
          {&Widgets.sv_toggle/1, %{param: "valve"}},
          {&Widgets.sv_choice/1, %{param: "mode"}},
          {&Widgets.sv_form/1, %{param: "value", inner_block: []}},
          {&Widgets.sv_field/1, %{param: "value", path: "pressure"}}
        ] do
      d = doc(fun, Map.merge(%{sys: s, role: "manifold"}, assigns))
      assert Enum.any?(LazyHTML.query(d, "[disabled][title^=Locked]")), inspect(fun)
      assert Enum.empty?(LazyHTML.query(d, "[data-offline]")), inspect(fun)
    end

    d = doc(&Widgets.sv_svg_state/1, %{sys: s, role: "manifold", param: "valve", inner_block: []})
    assert text_of(d, "title") =~ "Locked"
    assert Enum.empty?(LazyHTML.query(d, "[phx-click]"))

    assert Widgets.runnable?(s, "manifold", "stop")
    refute Widgets.runnable?(s, "manifold", "go")
    refute Widgets.writable?(s, "manifold")
    refute Widgets.runnable?(sys(writable?: false), "manifold", "stop")
  end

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

    test "no more digits than are of use, and all of them in the tooltip" do
      report = %{
        data_report: [9.977031, %{t: 1.0}],
        datainfo: %{"type" => "double", "unit" => "K"}
      }

      manifold = put_in(manifold().parameters, [param("value", report.datainfo)])

      sys =
        sys(
          modules: %{"manifold" => manifold},
          values: Map.put(stored_values(), {"manifold", "value"}, report)
        )

      for {assigns, shown} <- [
            {%{}, "9.977 K"},
            {%{unit: false}, "9.977"},
            {%{digits: 1}, "10.0 K"}
          ] do
        d =
          doc(
            &Widgets.sv_value/1,
            Map.merge(%{sys: sys, role: "manifold", param: "value"}, assigns)
          )

        assert text_of(d, "span[title]") == shown
        assert [title] = d |> LazyHTML.query("span[title]") |> LazyHTML.attribute("title")
        assert title =~ "9.977031 K"
      end

      d = doc(&Widgets.sv_svg_text/1, %{sys: sys, role: "manifold", param: "value"})
      assert LazyHTML.text(d) =~ "9.977 K"
      assert LazyHTML.to_html(d) =~ "9.977031 K"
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

  test "the outcome of a write is announced where a screen reader already listens" do
    target = Widgets.target("manifold", "label", nil)

    announced = fn state ->
      d = doc(&Widgets.sv_input/1, %{sys: sys(state), role: "manifold", param: "label"})
      # there, if empty, before there is anything to say
      assert [draft, write] = d |> LazyHTML.query("[role=status]") |> Enum.to_list()
      {LazyHTML.text(draft), LazyHTML.text(write)}
    end

    assert announced.([]) == {"", ""}
    assert announced.(writes: %{target => {:ok, "Accepted"}}) == {"", "Accepted"}
    assert announced.(writes: %{target => {:error, "too hot"}}) == {"", "too hot"}

    # an invalid edit made while the write was pending does not silence it
    drafts = %{target => %{text: "abc", error: "not a number"}}

    assert announced.(drafts: drafts, writes: %{target => {:ok, "Accepted"}}) ==
             {"not a number", "Accepted"}
  end

  test "a status without a text has its code in words" do
    s = sys()
    status = %{s.values[{"manifold", "status"}] | stat_string: "", stat_code: "NOT_READY"}

    d =
      doc(&Widgets.sv_status/1, %{
        sys: put_in(s.values[{"manifold", "status"}], status),
        role: "manifold"
      })

    assert text_of(d, "span span:last-child") == "Not ready"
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

    test "a coloured choice has the colour of its member, and each option its own" do
      assigns = %{sys: sys(), role: "manifold", param: "mode"}
      colour = fn code -> SecantServiceWeb.ValueFormat.enum_class(code) end
      class = fn d, query -> d |> LazyHTML.query(query) |> LazyHTML.attribute("class") end

      d = doc(&Widgets.sv_choice/1, Map.put(assigns, :coloured, true))
      [current] = d |> LazyHTML.query("option[selected]") |> LazyHTML.attribute("value")
      assert [badge] = class.(d, ".sv-coloured")
      assert badge =~ colour.(String.to_integer(current))

      codes = d |> LazyHTML.query("option") |> LazyHTML.attribute("value")
      assert class.(d, "option") == Enum.map(codes, &colour.(String.to_integer(&1)))

      assert [plain] = class.(doc(&Widgets.sv_choice/1, assigns), "select")
      assert String.trim(plain) == "select select-sm"

      # no colour without a member that is chosen
      for value <- [7, nil] do
        values =
          Map.put(stored_values(), {"manifold", "mode"}, %{
            data_report: [value, %{t: 1.0}],
            datainfo: @mode_info
          })

        d =
          doc(
            &Widgets.sv_choice/1,
            %{assigns | sys: sys(values: values)} |> Map.put(:coloured, true)
          )

        assert text_of(d, "option[selected]") == "—"
        assert [badge] = class.(d, ".sv-coloured")
        refute badge =~ "bg-"
      end
    end

    test "a choice asks before it writes when it is given a question" do
      assigns = %{sys: sys(), role: "manifold", param: "mode"}

      d = doc(&Widgets.sv_choice/1, Map.put(assigns, :confirm, "Set to %{option}?"))
      asks = ~s(select[id][phx-hook="ConfirmChoice"][data-question="Set to %{option}?"])
      assert d |> LazyHTML.query(asks) |> Enum.count() == 1

      d = doc(&Widgets.sv_choice/1, assigns)
      assert d |> LazyHTML.query("[phx-hook], [data-question]") |> Enum.count() == 0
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

    test "a command asks before it runs only when the view says so" do
      a = %{sys: sys(), role: "manifold"}
      question = "Open the manifold?"

      # with an argument and without: Enter in the field presses the button too
      for command <- ~w(go stop) do
        a = Map.put(a, :command, command)
        plain = doc(&Widgets.sv_command/1, a)
        assert plain |> LazyHTML.query("[data-confirm]") |> Enum.count() == 0

        asks = doc(&Widgets.sv_command/1, Map.put(a, :confirm, question))
        button = LazyHTML.query(asks, "form button[type=submit]")
        assert LazyHTML.attribute(button, "data-confirm") == [question]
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

    test "the first render and a change of a dependent attribute send updates" do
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

      sent =
        %{
          __changed__: %{digits: true},
          sys: sys(),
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
  end

  describe "derive/3" do
    defp tracked(changed),
      do: %{__changed__: changed, sys: sys(), role: "manifold", label: "x"}

    defp shown_of(sys), do: %{shown: Widgets.lookup(sys, "manifold", "valve")}

    test "marks derived keys changed only on first render, dependent attr changes, or different output" do
      assert Widgets.derive(tracked(nil), [:role], &shown_of(&1.sys)).__changed__ == nil

      unchanged = Widgets.derive(tracked(%{label: true}), [:role], &shown_of(&1.sys))
      refute Map.has_key?(unchanged.__changed__, :shown)
      assert unchanged.shown == {:ok, true, @bool}

      role_changed = Widgets.derive(tracked(%{role: true}), [:role], &shown_of(&1.sys))
      assert %{shown: true} = role_changed.__changed__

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
               expected: %{},
               optional: %{},
               commands: %{"flow" => ["stop"]}
             }

      assert SystemView.role_path(nil, "flow") == "flow"
      assert SystemView.role_path("", "flow") == "flow"
      assert SystemView.role_path("mfc_1", "flow") == "mfc_1.flow"
    end

    test "a value update through a panel under `at` sends only that value" do
      alias Phoenix.LiveView.Diff
      alias SecantServiceWeb.SystemViewWidgetsTestPanel, as: Panel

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
    test "numbers format with fixed decimals, width, optional unit, and safe edge cases" do
      [span] =
        doc(&Widgets.sv_value/1, %{
          sys: sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          digits: 3,
          width: 12
        })
        |> LazyHTML.query("span")
        |> Enum.to_list()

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

      # digits apply to numbers only: an enum keeps its name
      assert text_of(
               doc(&Widgets.sv_value/1, %{sys: sys(), role: "manifold", param: "mode", digits: 2}),
               "span"
             ) == "auto"

      # whole integer sent for a double still formats decimals; huge int doesn't crash
      for {pressure, expected} <- [
            {3, "3.00 mbar"},
            {Integer.pow(10, 400), Integer.to_string(Integer.pow(10, 400))}
          ] do
        values =
          Map.update!(stored_values(), {"manifold", "value"}, fn v ->
            %{
              v
              | data_report: [
                  %{"valves" => %{"v1" => false, "v3" => true}, "pressure" => pressure},
                  %{}
                ]
            }
          end)

        assert html(&Widgets.sv_value/1, %{
                 sys: sys(values: values),
                 role: "manifold",
                 param: "value",
                 path: "pressure",
                 digits: 2
               }) =~ expected
      end

      # digits out of range never raise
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

    test "format_number/2 handles decimals, exponents, and out-of-range digits" do
      assert Widgets.format_number(1.26, 1) == "1.3"
      assert Widgets.format_number(123_456.0, 0) == "1.2e+5"
      assert Widgets.format_number(0.0001234, 2) == "1.23e-4"
      assert Widgets.format_number(0.0, 2) == "0.00"
      assert Widgets.format_number(42, 3) == "42"
      assert Widgets.format_number(1.5, 300) == "1.500000000000000"
      assert Widgets.format_number(1.5, -2) == "2"
    end

    test "blank strings, fixed-width status, and fixed-width errors use tooltips" do
      blank_values = Map.put(stored_values(), {"manifold", "label"}, %{data_report: ["", %{}]})

      assert html(&Widgets.sv_value/1, %{
               sys: sys(values: blank_values),
               role: "manifold",
               param: "label",
               blank: "empty"
             }) =~ ~r/text-muted[^>]*>\s*empty/

      [status_span] =
        doc(&Widgets.sv_status/1, %{sys: sys(), role: "manifold", width: 20})
        |> LazyHTML.query("[data-status]")
        |> Enum.to_list()

      assert LazyHTML.attribute(status_span, "style") == ["width: 20ch"]
      assert [status_title] = LazyHTML.attribute(status_span, "title")
      assert String.starts_with?(status_title, "ramping · ")
      assert status_title =~ "01.01.1970 00:00:01 UTC"

      err_values =
        Map.put(stored_values(), {"manifold", "mode"}, %{
          error_report: ["HardwareError", "valve stuck", %{}]
        })

      [err_span] =
        doc(&Widgets.sv_value/1, %{
          sys: sys(values: err_values),
          role: "manifold",
          param: "mode",
          width: 8
        })
        |> LazyHTML.query("span")
        |> Enum.to_list()

      assert LazyHTML.text(err_span) |> String.trim() == "HardwareError"
      assert LazyHTML.attribute(err_span, "title") == ["HardwareError: valve stuck"]
    end
  end

  test "controls and SVG groups have accessible names, descriptions, and feedback tooltips" do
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

    target = Widgets.target("manifold", "valve", nil)
    err_sys = sys(writes: %{target => {:error, "Rejected by node: a long reason"}})
    toggle = doc(&Widgets.sv_toggle/1, %{sys: err_sys, role: "manifold", param: "valve"})
    [button] = toggle |> LazyHTML.query("button[role=switch]") |> Enum.to_list()
    assert LazyHTML.attribute(button, "aria-label") == ["manifold valve"]
    [described] = LazyHTML.attribute(button, "aria-describedby")

    assert toggle |> LazyHTML.query("#" <> described) |> LazyHTML.text() |> String.trim() ==
             "true"

    assert toggle |> LazyHTML.query(".sv-feedback") |> LazyHTML.attribute("title") == [
             "Rejected by node: a long reason"
           ]

    empty_label =
      doc(&Widgets.sv_toggle/1, %{sys: sys(), role: "manifold", param: "valve", label: ""})

    assert empty_label
           |> LazyHTML.query("button[role=switch]")
           |> LazyHTML.attribute("aria-label") == ["manifold valve"]

    assert empty_label |> LazyHTML.query("label") |> Enum.to_list() == []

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

      # said as it is: without an answer, the valve may have switched
      unknown = "No answer — the value may or may not be applied"
      g = svg_state(sys(writes: %{target => {:error, unknown}}))
      assert [label] = LazyHTML.attribute(g, "aria-label")
      assert String.ends_with?(label, ", " <> unknown)

      g = svg_state(sys(writes: %{target => {:error, "Rejected by node: nope"}}))
      assert LazyHTML.attribute(g, "data-write") == ["error"]
      assert g |> LazyHTML.query("title") |> LazyHTML.text() == "Rejected by node: nope"
      assert [label] = LazyHTML.attribute(g, "aria-label")
      assert String.ends_with?(label, ", Rejected by node: nope")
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

  describe "freshness in display widgets" do
    @now_ms 1_700_000_100_000

    defp readonly_sys(overrides \\ []) do
      ro_manifold = %{
        manifold()
        | parameters: [
            param("value", @value_info, true),
            param("status", @status_info, true),
            param("mode", @mode_info, false)
          ]
      }

      values = %{
        {"manifold", "value"} => %{
          data_report: [
            %{"valves" => %{"v1" => false, "v3" => true}, "pressure" => 1.2},
            %{t: 1_700_000_000.0, e: 0.05}
          ],
          datainfo: @value_info
        },
        {"manifold", "mode"} => %{
          data_report: [2, %{t: 1_700_000_000.0}],
          datainfo: @mode_info
        },
        {"manifold", "status"} => %{
          data_report: [[300, "ramping"], %{t: 1_700_000_000.0}],
          stat_code: "BUSY",
          stat_string: "ramping",
          stat_color: :busy,
          datainfo: @status_info
        }
      }

      sys(
        Keyword.merge(
          [
            modules: %{"manifold" => ro_manifold},
            values: values,
            poll_intervals: %{"manifold" => 2_000}
          ],
          overrides
        )
      )
    end

    test "live sv_value is layout-safe by default, greys out readonly stale values, and supports opt-in freshness" do
      [span] =
        doc(&Widgets.sv_value/1, %{
          sys: readonly_sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          width: 10,
          now_ms: @now_ms
        })
        |> LazyHTML.query("span")
        |> Enum.to_list()

      assert LazyHTML.text(span) |> String.trim() == "1.2 mbar"
      assert LazyHTML.attribute(span, "data-value-stale") == ["true"]
      assert LazyHTML.attribute(span, "data-threshold-ms") == ["20000"]
      assert [tip] = LazyHTML.attribute(span, "title")
      assert tip =~ "updated 1 min ago"
      assert tip =~ "14.11.2023 22:13:20 UTC"
      assert tip =~ "± 0.05 mbar"

      # Opt-in inline freshness renders age span alongside value
      inline_html =
        html(&Widgets.sv_value/1, %{
          sys: readonly_sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          freshness: true,
          now_ms: @now_ms
        })

      assert inline_html =~ "data-freshness-age"
      assert inline_html =~ "updated 1 min ago"
      assert inline_html =~ "tabular-nums"

      # Fresh opt-in sv_value below staleness threshold (10x pollinterval = 20 s) hides inline age
      fresh_inline_html =
        html(&Widgets.sv_value/1, %{
          sys: readonly_sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          freshness: true,
          now_ms: 1_700_000_010_000
        })

      assert fresh_inline_html =~ ~r/<span[^>]*data-freshness-age[^>]*class="[^"]*hidden[^"]*"/

      # Writable parameter never greys out
      writable_html =
        html(&Widgets.sv_value/1, %{
          sys: readonly_sys(),
          role: "manifold",
          param: "mode",
          now_ms: @now_ms
        })

      refute writable_html =~ ~s(data-value-stale="true")
      assert writable_html =~ "14.11.2023 22:13:20 UTC"
    end

    test "live sv_status never marks stale while exposing tooltips, and sv_svg_text marks stale readonly values" do
      status_html =
        html(&Widgets.sv_status/1, %{sys: readonly_sys(), role: "manifold", now_ms: @now_ms})

      refute status_html =~ "data-value-stale"
      assert status_html =~ ~s(data-readonly="false")
      assert status_html =~ "ramping · updated 1 min ago"
      assert status_html =~ "14.11.2023 22:13:20 UTC"

      status_value_html =
        html(&Widgets.sv_value/1, %{
          sys: readonly_sys(),
          role: "manifold",
          param: "status",
          now_ms: @now_ms
        })

      refute status_value_html =~ "data-value-stale"
      assert status_value_html =~ "14.11.2023 22:13:20 UTC"

      svg_html =
        html(&Widgets.sv_svg_text/1, %{
          sys: readonly_sys(),
          role: "manifold",
          param: "value",
          path: "pressure",
          now_ms: @now_ms
        })

      assert svg_html =~ ~s(data-value-stale="true")
      assert svg_html =~ "<title data-freshness-title>"
      assert svg_html =~ "± 0.05 mbar"
    end

    test "historical widgets omit live staleness and age while exposing recorded timestamp" do
      hist_sys = readonly_sys(mode: :historical)

      val_html =
        html(&Widgets.sv_value/1, %{
          sys: hist_sys,
          role: "manifold",
          param: "value",
          path: "pressure",
          freshness: true,
          now_ms: @now_ms
        })

      assert val_html =~ ~s(data-mode="historical")
      refute val_html =~ "data-value-stale"
      refute val_html =~ "data-freshness-age"
      assert val_html =~ "14.11.2023 22:13:20 UTC"
      assert val_html =~ "± 0.05 mbar"

      svg_html =
        html(&Widgets.sv_svg_text/1, %{
          sys: hist_sys,
          role: "manifold",
          param: "value",
          path: "pressure",
          now_ms: @now_ms
        })

      assert svg_html =~ ~s(data-mode="historical")
      refute svg_html =~ "data-value-stale"
      assert svg_html =~ "14.11.2023 22:13:20 UTC"
    end
  end
end
