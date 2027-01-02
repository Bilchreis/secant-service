defmodule SecantServiceWeb.ParameterValueDisplayTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SecantServiceWeb.Components.ParameterFormFieldComponents
  alias SecantServiceWeb.Components.ParameterValueDisplay

  defp socket(assigns) do
    %Phoenix.LiveView.Socket{assigns: Map.merge(%{__changed__: %{}, set_pending: false}, assigns)}
  end

  test "a Set on a read-only parameter is rejected on the server" do
    socket = socket(%{parameter: %{readonly: true, name: "value"}, set_feedback: nil})

    params = %{"form_type" => "simple", "value" => "1.0", "parameter" => "target"}

    assert {:noreply, socket} =
             ParameterValueDisplay.handle_event("set_parameter", params, socket)

    assert socket.assigns.set_feedback == {:error, "This parameter is read-only"}
  end

  test "skips building unused forms for hero and read-only displays" do
    base = %{
      class: "",
      host: "127.0.0.1",
      port: 10_767,
      module_name: "mod",
      location: "module_dash",
      id_str: "p1"
    }

    array_param = %{
      id: 101,
      name: "value",
      readonly: true,
      datainfo: %{"type" => "array", "members" => %{"type" => "double"}}
    }

    {:ok, hero_sock} =
      ParameterValueDisplay.update(
        Map.merge(base, %{parameter: array_param, variant: :hero}),
        socket(%{})
      )

    assert hero_sock.assigns.set_form == nil
    assert hero_sock.assigns.modal_form == nil

    writable_scalar = %{id: 102, name: "target", readonly: false, datainfo: %{"type" => "double"}}

    {:ok, scalar_sock} =
      ParameterValueDisplay.update(
        Map.merge(base, %{parameter: writable_scalar, variant: :row}),
        socket(%{})
      )

    assert %Phoenix.HTML.Form{} = scalar_sock.assigns.set_form
    assert scalar_sock.assigns.modal_form == nil

    writable_struct = %{
      id: 103,
      name: "config",
      readonly: false,
      datainfo: %{"type" => "struct", "members" => %{"a" => %{"type" => "double"}}}
    }

    {:ok, struct_sock} =
      ParameterValueDisplay.update(
        Map.merge(base, %{parameter: writable_struct, variant: :row}),
        socket(%{})
      )

    assert %Phoenix.HTML.Form{} = struct_sock.assigns.set_form
    assert %Phoenix.HTML.Form{} = struct_sock.assigns.modal_form
  end

  describe "ParameterFormFieldComponents.input_parameter/1" do
    test "renders step=any for double and step=1 for int/scaled with unit and range" do
      double_di = %{"type" => "double", "unit" => "K", "min" => 0, "max" => 500}
      int_di = %{"type" => "int", "min" => 1, "max" => 10}

      html_double =
        render_component(&ParameterFormFieldComponents.input_parameter/1,
          datainfo: double_di,
          modal_form: Phoenix.Component.to_form(%{}),
          path: ["arg"],
          parameter_id: "p1",
          location: "inspector"
        )

      assert html_double =~ ~s(name="arg")
      assert html_double =~ ~s(type="number")
      assert html_double =~ ~s(step="any")
      assert html_double =~ ~s(placeholder="0 … 500")
      assert html_double =~ ">K<"

      html_int =
        render_component(&ParameterFormFieldComponents.input_parameter/1,
          datainfo: int_di,
          modal_form: Phoenix.Component.to_form(%{}),
          path: ["arg"],
          parameter_id: "p2",
          location: "inspector"
        )

      assert html_int =~ ~s(step="1")
      assert html_int =~ ~s(placeholder="1 … 10")
    end

    test "renders explicit select with choose prompt for bool and enum" do
      bool_html =
        render_component(&ParameterFormFieldComponents.input_parameter/1,
          datainfo: %{"type" => "bool"},
          modal_form: Phoenix.Component.to_form(%{}),
          path: ["arg"],
          parameter_id: "b1",
          location: "inspector"
        )

      assert bool_html =~ "<select"
      assert bool_html =~ "choose…"
      assert bool_html =~ ~s(value="true")
      assert bool_html =~ ~s(value="false")
      refute bool_html =~ ~s(type="checkbox")

      enum_html =
        render_component(&ParameterFormFieldComponents.input_parameter/1,
          datainfo: %{"type" => "enum", "members" => %{"off" => 0, "on" => 1}},
          modal_form: Phoenix.Component.to_form(%{}),
          path: ["arg"],
          parameter_id: "e1",
          location: "inspector"
        )

      assert enum_html =~ "<select"
      assert enum_html =~ "choose…"
      assert enum_html =~ ~s(value="0")
      assert enum_html =~ ~s(value="1")
    end

    test "orders required struct members before optional members and marks optionals" do
      di = %{
        "type" => "struct",
        "members" => %{
          "alpha_opt" => %{"type" => "string"},
          "zebra_req" => %{"type" => "double"},
          "beta_req" => %{"type" => "int"}
        },
        "optional" => ["alpha_opt"]
      }

      html =
        render_component(&ParameterFormFieldComponents.input_parameter/1,
          datainfo: di,
          modal_form: Phoenix.Component.to_form(%{}),
          path: ["value"],
          parameter_id: "s1",
          location: "inspector"
        )

      {beta_pos, _} = :binary.match(html, "beta_req")
      {zebra_pos, _} = :binary.match(html, "zebra_req")
      {alpha_pos, _} = :binary.match(html, "alpha_opt")

      assert beta_pos < zebra_pos
      assert zebra_pos < alpha_pos
      assert html =~ "(optional)"
    end
  end

  describe "ParameterValueDisplay modal refresh" do
    test "opening untouched modal refreshes fields from live parameter_value" do
      di = %{
        "type" => "struct",
        "members" => %{"target" => %{"type" => "double"}, "label" => %{"type" => "string"}}
      }

      initial_modal =
        Phoenix.Component.to_form(%{
          "location" => "parameter_value",
          "host" => "127.0.0.1",
          "port" => "10767",
          "parameter" => "target",
          "module" => "cryo",
          "form_type" => "modal",
          "value" => ""
        })

      sock =
        socket(%{
          parameter: %{id: 1, name: "target", readonly: false, datainfo: di},
          parameter_value: %{"target" => 295.5, "label" => "run1"},
          modal_form: initial_modal,
          modal_dirty: false,
          show_parameter_value_modal: false
        })

      assert {:noreply, sock} =
               ParameterValueDisplay.handle_event("open_parameter_value_modal", %{}, sock)

      assert sock.assigns.show_parameter_value_modal == true
      assert sock.assigns.modal_form.params["value.target"] == "295.5"
      assert sock.assigns.modal_form.params["value.label"] == "run1"

      assert Jason.decode!(sock.assigns.modal_form.params["value"]) == %{
               "target" => 295.5,
               "label" => "run1"
             }
    end

    test "opening dirty modal preserves user edits instead of overwriting" do
      di = %{"type" => "struct", "members" => %{"target" => %{"type" => "double"}}}

      edited_modal =
        Phoenix.Component.to_form(%{
          "form_type" => "modal",
          "value" => ~s({"target": 100.0}),
          "value.target" => "100.0"
        })

      sock =
        socket(%{
          parameter: %{id: 1, name: "target", readonly: false, datainfo: di},
          parameter_value: %{"target" => 295.5},
          modal_form: edited_modal,
          modal_dirty: true,
          show_parameter_value_modal: false
        })

      assert {:noreply, sock} =
               ParameterValueDisplay.handle_event("open_parameter_value_modal", %{}, sock)

      assert sock.assigns.modal_form.params["value.target"] == "100.0"
    end
  end

  describe "ParameterValueDisplay freshness and qualifier retention" do
    @now_ms 1_700_000_100_000

    test "retains qualifiers and received_at on value_update and Set reply" do
      di = %{"type" => "double", "unit" => "K"}

      set_form =
        Phoenix.Component.to_form(%{
          "form_type" => "simple",
          "host" => "127.0.0.1",
          "port" => "10767",
          "module" => "temp",
          "parameter" => "target",
          "location" => "parameter_value",
          "value" => "20.0"
        })

      sock =
        socket(%{
          parameter: %{id: 1, name: "target", readonly: false, datainfo: di},
          parameter_value: 20.0,
          parameter_error: nil,
          parameter_qualifiers: %{},
          parameter_received_at: nil,
          set_form: set_form,
          draft_dirty: false,
          set_feedback: nil
        })

      {:ok, sock} =
        ParameterValueDisplay.update(
          %{
            value_update: %{
              data_report: [25.0, %{t: 1_700_000_090.0, e: 0.05}],
              received_at: 1_700_000_091_000
            }
          },
          sock
        )

      assert sock.assigns.parameter_value == 25.0
      assert sock.assigns.parameter_qualifiers == %{t: 1_700_000_090.0, e: 0.05}
      assert sock.assigns.parameter_received_at == 1_700_000_091_000

      {:ok, sock} =
        ParameterValueDisplay.update(
          %{
            set_result: {:changed, "temp", "target", [30.0, %{t: 1_700_000_098.0, e: 0.01}]},
            unsigned_params: %{
              "form_type" => "simple",
              "host" => "127.0.0.1",
              "port" => "10767",
              "module" => "temp",
              "parameter" => "target",
              "value" => "30.0"
            }
          },
          sock
        )

      assert sock.assigns.parameter_value == 30.0
      assert sock.assigns.parameter_qualifiers == %{t: 1_700_000_098.0, e: 0.01}
      assert is_integer(sock.assigns.parameter_received_at)
    end

    test "updates pollinterval_ms on pollinterval_update" do
      sock = socket(%{pollinterval_ms: nil})

      {:ok, sock} =
        ParameterValueDisplay.update(%{pollinterval_update: %{data_report: [2.0, %{}]}}, sock)

      assert sock.assigns.pollinterval_ms == 2_000
    end

    test "renders stale hero/row for read-only values and non-stale compact target" do
      di = %{"type" => "double", "unit" => "K"}
      empty_form = Phoenix.Component.to_form(%{"value" => ""})

      base = %{
        id: "p1",
        id_str: "p1",
        class: "",
        host: "127.0.0.1",
        port: 10_767,
        module_name: "temp",
        location: "module_dash",
        set_form: empty_form,
        modal_form: empty_form,
        modal_dirty: false,
        show_parameter_value_modal: false,
        is_composite: false,
        set_pending: false,
        draft_dirty: false,
        set_feedback: nil,
        myself: nil,
        parameter_value: 25.0,
        parameter_error: nil,
        parameter_qualifiers: %{t: 1_700_000_000.0, e: 0.05},
        parameter_received_at: nil,
        pollinterval_ms: 2_000,
        now_ms: @now_ms
      }

      # Read-only :hero past 10 * 2 s = 20 s threshold -> stale with inline age & dev detail
      hero_html =
        render_component(
          &ParameterValueDisplay.render/1,
          Map.merge(base, %{
            variant: :hero,
            parameter: %{id: 1, name: "value", readonly: true, datainfo: di}
          })
        )

      assert hero_html =~ ~s(data-value-stale="true")
      assert hero_html =~ ~s(data-threshold-ms="20000")
      assert hero_html =~ "updated 1 min ago"
      assert hero_html =~ "sc-adv"
      assert hero_html =~ "± 0.05 K"

      # Writable :target past threshold -> never stale, no inline age line, hover details present
      target_html =
        render_component(
          &ParameterValueDisplay.render/1,
          Map.merge(base, %{
            variant: :target,
            parameter: %{id: 2, name: "target", readonly: false, datainfo: di}
          })
        )

      refute target_html =~ ~s(data-value-stale="true")
      refute target_html =~ "data-freshness-age"
      assert target_html =~ "current target"
      assert target_html =~ "14.11.2023 22:13:20 UTC"

      # Secondary config param on a custom card (location: module_dash) omits inline age
      gastype_card_html =
        render_component(
          &ParameterValueDisplay.render/1,
          Map.merge(base, %{
            variant: :row,
            location: "module_dash",
            parameter: %{id: 3, name: "gastype", readonly: false, datainfo: di}
          })
        )

      refute gastype_card_html =~ "data-freshness-age"
      assert gastype_card_html =~ "14.11.2023 22:13:20 UTC"

      # Main parameter (`target`) rendered as :row on a custom card keeps freshness metadata
      target_card_row_html =
        render_component(
          &ParameterValueDisplay.render/1,
          Map.merge(base, %{
            variant: :row,
            location: "module_dash",
            parameter: %{id: 4, name: "target", readonly: false, datainfo: di}
          })
        )

      assert target_card_row_html =~ "data-freshness-age"

      # Secondary param in the inspector (location: parameter_value) keeps inline age
      gastype_insp_html =
        render_component(
          &ParameterValueDisplay.render/1,
          Map.merge(base, %{
            variant: :row,
            location: "parameter_value",
            parameter: %{id: 3, name: "gastype", readonly: false, datainfo: di}
          })
        )

      assert gastype_insp_html =~ "data-freshness-age"
      # Read-only status parameter in the inspector never greys out or shows inline age,
      # while still exposing hover/focus timestamp and dev details
      status_insp_html =
        render_component(
          &ParameterValueDisplay.render/1,
          Map.merge(base, %{
            variant: :row,
            location: "parameter_value",
            parameter: %{id: 5, name: "status", readonly: true, datainfo: di}
          })
        )

      refute status_insp_html =~ "data-value-stale"
      refute status_insp_html =~ "data-freshness-age"
      assert status_insp_html =~ "updated 1 min ago"
      assert status_insp_html =~ "14.11.2023 22:13:20 UTC"
      assert status_insp_html =~ "sc-adv"
    end
  end

  describe "ModuleIndicator freshness" do
    @now_ms 1_700_000_100_000

    test "never marks status stale while still exposing last update time on hover" do
      alias SecantServiceWeb.Components.ModuleIndicator

      base = %{
        id: "module_indicator_mod:127.0.0.1:10767:temp",
        module_name: "temp",
        highest_if_class: "Drivable",
        status_param: %{name: "status", readonly: true, datainfo: %{}},
        status_value: %{
          data_report: [[100, "idle"], %{t: 1_700_000_000.0}],
          stat_code: "IDLE",
          stat_color: :idle,
          stat_string: "idle"
        },
        now_ms: @now_ms,
        indicator_select: :inner
      }

      online_html =
        render_component(&ModuleIndicator.render/1, Map.put(base, :node_state, :initialized))

      refute online_html =~ "data-value-stale"
      assert online_html =~ ~s(data-readonly="false")
      assert online_html =~ "idle · updated 1 min ago · 14.11.2023 22:13:20 UTC"

      offline_html =
        render_component(&ModuleIndicator.render/1, Map.put(base, :node_state, :disconnected))

      refute offline_html =~ "data-value-stale"
      assert offline_html =~ "Offline"
      assert offline_html =~ "last known: idle · updated 1 min ago · 14.11.2023 22:13:20 UTC"
    end
  end
end
