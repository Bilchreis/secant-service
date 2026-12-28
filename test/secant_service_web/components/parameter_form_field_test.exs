defmodule SecantServiceWeb.Components.ParameterFormFieldTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SecantServiceWeb.Components.ParameterFormFieldComponents

  defp names(datainfo, opts) do
    assigns = [
      datainfo: datainfo,
      modal_form: Phoenix.Component.to_form(%{}),
      max_depth: 3,
      parameter_id: "1",
      location: "modal"
    ]

    (&ParameterFormFieldComponents.input_parameter/1)
    |> render_component(assigns ++ opts)
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("input, select")
    |> LazyHTML.attribute("aria-label")
  end

  test "every field has the name of what it sets" do
    number = %{"type" => "double"}
    position = %{"type" => "tuple", "members" => [number, %{"type" => "bool"}]}
    # a member can be called what a tuple's item is called in the form
    struct = %{"type" => "struct", "members" => %{"f1" => number, "position" => position}}

    assert names(number, []) == ["Value"]

    assert names(struct, name: "Argument") == [
             "Argument, f1",
             "Argument, position, item 1",
             "Argument, position, item 2"
           ]
  end
end
