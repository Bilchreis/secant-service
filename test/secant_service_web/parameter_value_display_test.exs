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
end
