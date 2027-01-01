defmodule SecantServiceWeb.CommandDisplayTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SecantServiceWeb.Components.CommandDisplay

  defp socket do
    %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        id_str: "cmd",
        node_id: {~c"127.0.0.1", 10_767},
        module_name: "mod",
        command: %{name: "go"}
      }
    }
  end

  defp init_socket(command, opts \\ []) do
    assigns = %{
      class: "",
      host: "127.0.0.1",
      port: 10_767,
      module_name: "cryo",
      command: command,
      location: Keyword.get(opts, :location, "inspector"),
      id_str: "inspector:127.0.0.1:10767:cryo:#{command.name}",
      variant: Keyword.get(opts, :variant, :row)
    }

    {:ok, sock} = CommandDisplay.mount(%Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}})
    {:ok, sock} = CommandDisplay.update(assigns, sock)
    sock
  end

  defp render_cmd(command, opts \\ []) do
    render_component(CommandDisplay, %{
      id: "cmd-#{command.id}",
      class: "",
      host: "127.0.0.1",
      port: 10_767,
      module_name: "cryo",
      command: command,
      location: Keyword.get(opts, :location, "inspector"),
      id_str: "cmd-#{command.id}",
      variant: Keyword.get(opts, :variant, :row)
    })
  end

  # secant_client answers {:error, :not_connected} at once when the TCP link
  # is down, instead of waiting for the request to time out.
  test "a command the node could not be sent reports the node as not connected" do
    assert {:ok, socket} =
             CommandDisplay.update(%{return_value: {:error, :not_connected}}, socket())

    assert socket.assigns.last_result == {:error, "Not sent: node not connected"}

    # the page adds the name of the node
    assert_received {:command_failed, {~c"127.0.0.1", 10_767}, "mod:go: not sent, " <> _}
  end

  test "button variant exposes command description as hover title and uses primary tone for custom commands" do
    cmd = %{
      id: 10,
      name: "calibrate",
      description: "Run sensor calibration",
      datainfo: %{"type" => "command"}
    }

    html = render_cmd(cmd, variant: :button)
    assert html =~ ~s(title="Run sensor calibration")
    assert html =~ "border-primary"
    assert html =~ "text-ink"
  end

  test "struct command renders typed controls, optional marker, editable JSON preview, and collapsed datatype" do
    cmd = %{
      id: 11,
      name: "configure_ramp",
      description: "Configure a ramp",
      datainfo: %{
        "type" => "command",
        "argument" => %{
          "type" => "struct",
          "members" => %{
            "target" => %{"type" => "double", "unit" => "K", "min" => 0, "max" => 500},
            "mode" => %{"type" => "enum", "members" => %{"linear" => 0, "step" => 1}},
            "label" => %{"type" => "string"}
          },
          "optional" => ["label"]
        }
      }
    }

    html = render_cmd(cmd)

    assert html =~ ~s(name="value.target")
    assert html =~ ~s(step="any")
    assert html =~ ~s(name="value.mode")
    assert html =~ "choose…"
    assert html =~ ~s(name="value.label")
    assert html =~ "(optional)"
    assert html =~ "JSON preview"
    assert html =~ ~s(<textarea)

    # closed at first, then left as the user has it while they type
    details =
      html |> LazyHTML.from_fragment() |> LazyHTML.query(~s(details[id="cmd-arg-dtype:cmd-11"]))

    assert LazyHTML.text(details) =~ "Argument datatype"
    assert LazyHTML.attribute(details, "open") == []
    assert [mounted] = LazyHTML.attribute(details, "phx-mounted")
    assert mounted =~ "ignore_attrs" and mounted =~ "open"
  end

  test "tuple and scalar commands render appropriate typed controls" do
    tuple_cmd = %{
      id: 12,
      name: "set_pair",
      description: nil,
      datainfo: %{
        "type" => "command",
        "argument" => %{
          "type" => "tuple",
          "members" => [%{"type" => "int"}, %{"type" => "string"}]
        }
      }
    }

    tuple_html = render_cmd(tuple_cmd)
    assert tuple_html =~ ~s(name="value.f0")
    assert tuple_html =~ ~s(name="value.f1")
    assert tuple_html =~ "Item 1:"
    assert tuple_html =~ "Item 2:"

    enum_cmd = %{
      id: 13,
      name: "set_mode",
      description: nil,
      datainfo: %{
        "type" => "command",
        "argument" => %{"type" => "enum", "members" => %{"off" => 0, "on" => 1}}
      }
    }

    enum_html = render_cmd(enum_cmd)
    assert enum_html =~ ~s(name="arg")
    assert enum_html =~ "<select"
    assert enum_html =~ "choose…"

    bool_cmd = %{
      id: 14,
      name: "toggle",
      description: nil,
      datainfo: %{"type" => "command", "argument" => %{"type" => "bool"}}
    }

    bool_html = render_cmd(bool_cmd)
    assert bool_html =~ ~s(name="arg")
    assert bool_html =~ ~s(value="true")
    assert bool_html =~ ~s(value="false")
    assert bool_html =~ "choose…"
  end

  test "blank initial values block submission until required fields are filled and omit optionals" do
    cmd = %{
      id: 15,
      name: "ramp",
      description: "Ramp",
      datainfo: %{
        "type" => "command",
        "argument" => %{
          "type" => "struct",
          "members" => %{
            "target" => %{"type" => "double"},
            "note" => %{"type" => "string"}
          },
          "optional" => ["note"]
        }
      }
    }

    sock = init_socket(cmd)
    assert sock.assigns.arg_form.params["value"] == ""

    # Submitting blank blocks execution
    assert {:noreply, sock} = CommandDisplay.handle_event("set_arg", %{"value" => ""}, sock)
    assert sock.assigns.running == false
    assert [{"Missing required fields: target", []}] = sock.assigns.arg_form[:value].errors

    # Typing required field updates JSON preview and leaves optional omitted
    assert {:noreply, sock} =
             CommandDisplay.handle_event(
               "validate_arg",
               %{"_target" => ["value.target"], "value" => "", "value.target" => "300.5"},
               sock
             )

    assert sock.assigns.arg_form.errors == []
    assert Jason.decode!(sock.assigns.arg_form.params["value"]) == %{"target" => 300.5}
  end

  test "preserves entered values across modal close/reopen and command completion" do
    cmd = %{
      id: 16,
      name: "ramp",
      description: "Ramp",
      datainfo: %{
        "type" => "command",
        "argument" => %{
          "type" => "struct",
          "members" => %{"target" => %{"type" => "double"}, "rate" => %{"type" => "double"}}
        }
      }
    }

    sock = init_socket(cmd)

    {:noreply, sock} = CommandDisplay.handle_event("open_arg_modal", %{}, sock)

    {:noreply, sock} =
      CommandDisplay.handle_event(
        "validate_arg",
        %{"_target" => ["value"], "value" => ~s({"target": 300, "rate": 2})},
        sock
      )

    assert sock.assigns.arg_form.params["value.target"] == "300"
    assert sock.assigns.arg_form.params["value.rate"] == "2"

    {:ok, sock} = CommandDisplay.update(%{return_value: {:done, "cryo", "ramp", [nil]}}, sock)
    {:noreply, sock} = CommandDisplay.handle_event("close_arg_modal", %{}, sock)
    {:noreply, sock} = CommandDisplay.handle_event("open_arg_modal", %{}, sock)

    assert sock.assigns.arg_form.params["value.target"] == "300"
    assert sock.assigns.arg_form.params["value.rate"] == "2"
    assert Jason.decode!(sock.assigns.arg_form.params["value"]) == %{"target" => 300, "rate" => 2}
  end

  test "scalar blank submit is blocked with Enter an argument error" do
    cmd = %{
      id: 17,
      name: "set_temp",
      description: nil,
      datainfo: %{"type" => "command", "argument" => %{"type" => "double"}}
    }

    sock = init_socket(cmd)
    assert {:noreply, sock} = CommandDisplay.handle_event("set_arg", %{"value" => ""}, sock)
    assert sock.assigns.running == false
    assert [{"Enter an argument", []}] = sock.assigns.arg_form[:value].errors
  end
end
