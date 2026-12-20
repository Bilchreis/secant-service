defmodule SecantService.NodeControlTest do
  @moduledoc """
  Validation of values before they are sent to a node. Datainfo comes from the
  database with string keys; values come from what the user typed.
  """
  use ExUnit.Case, async: true

  alias SecantService.NodeControl

  defp form(params \\ %{}), do: Phoenix.Component.to_form(params)

  defp ok?(datainfo, value),
    do: match?({:ok, _}, NodeControl.validate_against_datainfo(datainfo, value))

  describe "validate_against_datainfo/2" do
    test "numbers respect min and max" do
      di = %{"type" => "double", "min" => 0, "max" => 10}
      assert ok?(di, 5.5)
      refute ok?(di, -1)
      refute ok?(di, 11)
      refute ok?(di, "5")

      int = %{"type" => "int", "min" => 1, "max" => 3}
      assert ok?(int, 2)
      refute ok?(int, 2.5)
      refute ok?(int, 4)
    end

    test "enum values must be members" do
      di = %{"type" => "enum", "members" => %{"off" => 0, "on" => 1}}
      assert ok?(di, 1)
      refute ok?(di, 2)
      refute ok?(di, "on")
    end

    test "strings respect length and the ASCII rule" do
      di = %{"type" => "string", "maxchars" => 3}
      assert ok?(di, "abc")
      refute ok?(di, "abcd")
      refute ok?(di, "äb")
      assert ok?(Map.put(di, "isUTF8", true), "äb")
    end

    test "arrays check length and members" do
      di = %{"type" => "array", "minlen" => 1, "maxlen" => 2, "members" => %{"type" => "int"}}
      assert ok?(di, [1, 2])
      refute ok?(di, [])
      refute ok?(di, [1, 2, 3])
      refute ok?(di, [1, 1.5])
    end

    test "tuples check arity and member types" do
      di = %{"type" => "tuple", "members" => [%{"type" => "int"}, %{"type" => "string"}]}
      assert ok?(di, [1, "a"])
      refute ok?(di, [1])
      refute ok?(di, ["a", 1])
    end

    test "struct members listed as optional may be omitted" do
      di = %{
        "type" => "struct",
        "members" => %{"a" => %{"type" => "int"}, "b" => %{"type" => "int"}},
        "optional" => ["b"]
      }

      assert ok?(di, %{"a" => 1})
      assert ok?(di, %{"a" => 1, "b" => 2})
      refute ok?(di, %{"b" => 2})
      assert {:error, "Field 'a'" <> _} = NodeControl.validate_against_datainfo(di, %{"a" => "x"})
    end

    test "matrix values with len and blob validate" do
      di = %{"type" => "matrix", "names" => ["x", "y"], "maxlen" => [4, 4]}
      blob = Base.encode64(<<0::64>>)

      assert ok?(di, %{"len" => [2, 2], "blob" => blob})
      refute ok?(di, %{"len" => [5, 2], "blob" => blob})
      refute ok?(di, %{"len" => [2], "blob" => blob})
      refute ok?(di, %{"len" => [2, 2], "blob" => "not base64!"})
    end
  end

  describe "validate/3" do
    test "accepts plain text for a string parameter" do
      f = NodeControl.validate(%{"value" => "hello"}, %{"type" => "string"}, form())
      assert f.errors == []
      assert f.params["value"] == ~s("hello")
    end

    test "decodes struct values without creating atoms" do
      di = %{"type" => "struct", "members" => %{"a" => %{"type" => "int"}}}
      key = "never_seen_member_#{System.unique_integer([:positive])}"

      f = NodeControl.validate(%{"value" => ~s({"a": 1, "#{key}": 2})}, di, form())
      assert f.errors == []
      assert_raise ArgumentError, fn -> String.to_existing_atom(key) end
    end

    test "explains a decimal comma" do
      f = NodeControl.validate(%{"value" => "1,5"}, %{"type" => "double"}, form())
      assert [value: {"Use a decimal point, e.g. 1.5", []}] = f.errors
    end
  end

  describe "validate_modal/3" do
    @struct_di %{
      "type" => "struct",
      "members" => %{
        "speed" => %{"type" => "double", "max" => 10},
        "pos" => %{"type" => "tuple", "members" => [%{"type" => "int"}, %{"type" => "int"}]}
      }
    }

    @current %{"speed" => 1.0, "pos" => [0, 0]}

    defp modal(value), do: form(%{"value" => Jason.encode!(value)})

    test "a valid member edit is merged into the whole value" do
      params = %{
        "_target" => ["value.speed"],
        "value" => Jason.encode!(@current),
        "value.speed" => "2.5"
      }

      f = NodeControl.validate_modal(params, @struct_di, modal(@current))

      assert f.errors == []
      assert Jason.decode!(f.params["value"]) == %{"speed" => 2.5, "pos" => [0, 0]}
    end

    test "a tuple element inside a struct can be edited" do
      params = %{
        "_target" => ["value.pos.f1"],
        "value" => Jason.encode!(@current),
        "value.pos.f1" => "7"
      }

      f = NodeControl.validate_modal(params, @struct_di, modal(@current))
      assert Jason.decode!(f.params["value"])["pos"] == [0, 7]
    end

    test "an invalid member is reported on that member's field" do
      params = %{
        "_target" => ["value.speed"],
        "value" => Jason.encode!(@current),
        "value.speed" => "99"
      }

      f = NodeControl.validate_modal(params, @struct_di, modal(@current))
      assert [{"Value 99 is above maximum 10", []}] = f["value.speed"].errors
      assert Jason.decode!(f.params["value"])["speed"] == 1.0
    end

    test "unknown field names are ignored and create no atoms" do
      name = "value.bogus_#{System.unique_integer([:positive])}"

      params = %{
        "_target" => [name],
        "value" => Jason.encode!(@current),
        name => "1"
      }

      f = NodeControl.validate_modal(params, @struct_di, modal(@current))
      assert f.errors == []
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end

    test "assembles a struct from an empty base and accepts unquoted strings" do
      di = %{
        "type" => "struct",
        "members" => %{
          "target" => %{"type" => "double"},
          "label" => %{"type" => "string"},
          "note" => %{"type" => "string"}
        },
        "optional" => ["note"]
      }

      empty_form = form(%{"value" => ""})

      f1 =
        NodeControl.validate_modal(
          %{"_target" => ["value.target"], "value" => "", "value.target" => "300.5"},
          di,
          empty_form
        )

      assert Jason.decode!(f1.params["value"]) == %{"target" => 300.5}
      assert [{"Missing required fields: label", []}] = f1[:value].errors

      f2 =
        NodeControl.validate_modal(
          %{
            "_target" => ["value.label"],
            "value" => f1.params["value"],
            "value.target" => "300.5",
            "value.label" => "sample_A"
          },
          di,
          f1
        )

      assert f2.errors == []
      assert Jason.decode!(f2.params["value"]) == %{"target" => 300.5, "label" => "sample_A"}
    end

    test "optional struct members can be filled and cleared back to omitted" do
      di = %{
        "type" => "struct",
        "members" => %{
          "target" => %{"type" => "double"},
          "note" => %{"type" => "string"}
        },
        "optional" => ["note"]
      }

      f1 =
        NodeControl.validate_modal(
          %{"_target" => ["value.note"], "value" => ~s({"target": 10}), "value.note" => "hi"},
          di,
          modal(%{"target" => 10})
        )

      assert f1.errors == []
      assert Jason.decode!(f1.params["value"]) == %{"target" => 10, "note" => "hi"}

      f2 =
        NodeControl.validate_modal(
          %{"_target" => ["value.note"], "value" => f1.params["value"], "value.note" => ""},
          di,
          f1
        )

      assert f2.errors == []
      assert Jason.decode!(f2.params["value"]) == %{"target" => 10}
    end

    test "clearing a required struct member removes it and reports it missing" do
      di = %{
        "type" => "struct",
        "members" => %{
          "target" => %{"type" => "double"},
          "rate" => %{"type" => "double"}
        }
      }

      f =
        NodeControl.validate_modal(
          %{
            "_target" => ["value.target"],
            "value" => ~s({"target": 10, "rate": 2}),
            "value.target" => ""
          },
          di,
          modal(%{"target" => 10, "rate" => 2})
        )

      assert f["value.target"].errors == []
      assert [{"Missing required fields: target", []}] = f[:value].errors
      assert Jason.decode!(f.params["value"]) == %{"rate" => 2}
    end

    test "assembles a tuple from an empty base" do
      di = %{"type" => "tuple", "members" => [%{"type" => "int"}, %{"type" => "string"}]}

      f1 =
        NodeControl.validate_modal(
          %{"_target" => ["value.f0"], "value" => "", "value.f0" => "1"},
          di,
          form(%{"value" => ""})
        )

      assert Jason.decode!(f1.params["value"]) == [1, nil]
      assert f1[:value].errors != []

      f2 =
        NodeControl.validate_modal(
          %{"_target" => ["value.f1"], "value" => f1.params["value"], "value.f1" => "hi"},
          di,
          f1
        )

      assert f2.errors == []
      assert Jason.decode!(f2.params["value"]) == [1, "hi"]
    end

    test "editing JSON preview reverse-syncs valid values back into form fields" do
      di = %{
        "type" => "struct",
        "members" => %{
          "target" => %{"type" => "double"},
          "label" => %{"type" => "string"},
          "note" => %{"type" => "string"}
        },
        "optional" => ["note"]
      }

      initial = form(%{"value" => "", "value.note" => "stale"})

      f =
        NodeControl.validate_modal(
          %{"_target" => ["value"], "value" => ~s({"target": 250.5, "label": "cool"})},
          di,
          initial
        )

      assert f.errors == []
      assert f.params["value.target"] == "250.5"
      assert f.params["value.label"] == "cool"
      assert f.params["value.note"] == ""
    end

    test "invalid JSON in preview reports error and keeps existing field values intact" do
      di = %{"type" => "struct", "members" => %{"target" => %{"type" => "double"}}}
      initial = form(%{"value" => ~s({"target": 1}), "value.target" => "1"})

      f =
        NodeControl.validate_modal(
          %{"_target" => ["value"], "value" => "{broken"},
          di,
          initial
        )

      assert [{"Invalid JSON format", []}] = f[:value].errors
      assert f.params["value.target"] == "1"
    end

    test "supports top-level scalar arg field synced two-way with JSON preview" do
      enum_di = %{"type" => "enum", "members" => %{"off" => 0, "on" => 1}}

      f1 =
        NodeControl.validate_modal(
          %{"_target" => ["arg"], "arg" => "1", "value" => ""},
          enum_di,
          form(%{"value" => ""})
        )

      assert f1.errors == []
      assert f1.params["arg"] == "1"
      assert f1.params["value"] == "1"

      f2 =
        NodeControl.validate_modal(
          %{"_target" => ["value"], "arg" => "1", "value" => "0"},
          enum_di,
          f1
        )

      assert f2.errors == []
      assert f2.params["arg"] == "0"
      assert f2.params["value"] == "0"

      string_di = %{"type" => "string"}

      f3 =
        NodeControl.validate_modal(
          %{"_target" => ["arg"], "arg" => "hello", "value" => ""},
          string_di,
          form(%{"value" => ""})
        )

      assert f3.errors == []
      assert f3.params["arg"] == "hello"
      assert f3.params["value"] == ~s("hello")

      f4 =
        NodeControl.validate_modal(
          %{"_target" => ["value"], "arg" => "hello", "value" => ~s("world")},
          string_di,
          f3
        )

      assert f4.errors == []
      assert f4.params["arg"] == "world"
    end
  end

  describe "validate_modal_submit/4" do
    test "blocks blank required struct and accepts blank all-optional struct as {}" do
      req_di = %{"type" => "struct", "members" => %{"target" => %{"type" => "double"}}}

      f_req =
        NodeControl.validate_modal_submit(
          %{"value" => ""},
          req_di,
          form(%{"value" => ""}),
          blank_error: "Enter an argument"
        )

      assert [{"Missing required fields: target", []}] = f_req[:value].errors

      opt_di = %{
        "type" => "struct",
        "members" => %{"note" => %{"type" => "string"}},
        "optional" => ["note"]
      }

      f_opt =
        NodeControl.validate_modal_submit(
          %{"value" => ""},
          opt_di,
          form(%{"value" => ""}),
          blank_error: "Enter an argument"
        )

      assert f_opt.errors == []
      assert f_opt.params["value"] == "{}"
    end

    test "flushes pending field edits on fast submit before debounce" do
      di = %{"type" => "struct", "members" => %{"target" => %{"type" => "double"}}}

      f =
        NodeControl.validate_modal_submit(
          %{"value" => "", "value.target" => "42.5"},
          di,
          form(%{"value" => ""})
        )

      assert f.errors == []
      assert Jason.decode!(f.params["value"]) == %{"target" => 42.5}
    end
  end

  describe "flatten_value/3" do
    test "returns an empty map for a nil top-level value" do
      di = %{"type" => "struct", "members" => %{"a" => %{"type" => "int"}}}
      assert NodeControl.flatten_value(nil, di) == %{}
    end

    test "flattens struct members with string or atom keys without creating atoms" do
      unseen = "unseen_opt_#{System.unique_integer([:positive])}"

      di = %{
        "type" => "struct",
        "members" => %{
          "label" => %{"type" => "string"},
          "enabled" => %{"type" => "bool"},
          "mode" => %{"type" => "enum", "members" => %{"off" => 0, "on" => 1}},
          "rate" => %{"type" => "double"},
          unseen => %{"type" => "string"}
        },
        "optional" => [unseen]
      }

      flat =
        NodeControl.flatten_value(
          %{"label" => "sample_A", "enabled" => true, "mode" => 1, "rate" => 2.5},
          di
        )

      assert flat == %{
               "value.label" => "sample_A",
               "value.enabled" => "true",
               "value.mode" => "1",
               "value.rate" => "2.5",
               "value.#{unseen}" => ""
             }

      assert_raise ArgumentError, fn -> String.to_existing_atom(unseen) end

      atom_flat =
        NodeControl.flatten_value(%{label: "cool", enabled: false, mode: 0, rate: 1.0}, di)

      assert atom_flat["value.label"] == "cool"
      assert atom_flat["value.enabled"] == "false"
      assert atom_flat["value.mode"] == "0"
    end

    test "flattens tuples and respects max_depth" do
      di = %{
        "type" => "tuple",
        "members" => [
          %{"type" => "int"},
          %{"type" => "string"},
          %{"type" => "struct", "members" => %{"x" => %{"type" => "int"}}}
        ]
      }

      assert NodeControl.flatten_value([1, "hi", %{"x" => 3}], di) == %{
               "value.f0" => "1",
               "value.f1" => "hi",
               "value.f2" => ~s({"x":3})
             }

      assert NodeControl.flatten_value([1, nil, nil], di) == %{
               "value.f0" => "1",
               "value.f1" => "",
               "value.f2" => ""
             }
    end

    test "flattens top-level scalar values under arg by default" do
      assert NodeControl.flatten_value("hello", %{"type" => "string"}) == %{"arg" => "hello"}
      assert NodeControl.flatten_value(true, %{"type" => "bool"}) == %{"arg" => "true"}
      assert NodeControl.flatten_value(2.5, %{"type" => "double"}) == %{"arg" => "2.5"}
    end
  end
end
