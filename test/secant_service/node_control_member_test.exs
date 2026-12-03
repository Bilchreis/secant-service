defmodule SecantService.NodeControlMemberTest do
  @moduledoc """
  The values the system views send: single struct members (a branch when the
  schema allows it, the whole value read fresh from the node otherwise) and
  command arguments.
  """
  use ExUnit.Case, async: true

  alias SecantService.NodeControl

  @bool %{"type" => "bool"}

  @valves %{
    "type" => "struct",
    "members" => %{"v1" => @bool, "v2" => @bool, "v3" => @bool},
    "optional" => ["v1", "v2", "v3"]
  }

  @strict_valves %{"type" => "struct", "members" => @valves["members"]}

  @value %{
    "type" => "struct",
    "members" => %{
      "valves" => @strict_valves,
      "pressure" => %{"type" => "double", "min" => 0, "max" => 100, "unit" => "mbar"},
      "setpoint" => %{"type" => "double", "min" => 0, "max" => 100}
    }
  }

  defp never_read, do: fn -> flunk("the current value must not be read") end
  defp reads(value), do: fn -> {:ok, value} end

  describe "members_payload" do
    test "branches alone: merged, nothing is read" do
      assert NodeControl.members_payload(@valves, [{"v1", true}, {"v3", false}], never_read()) ==
               {:ok, %{"v1" => true, "v3" => false}}
    end

    test "otherwise every member is replaced in the current value" do
      current = %{
        "valves" => %{"v1" => false, "v2" => true, "v3" => false},
        "pressure" => 1.2,
        "setpoint" => 5.0
      }

      assert {:ok, sent} =
               NodeControl.members_payload(
                 @value,
                 [{"valves.v1", true}, {"setpoint", 7.0}],
                 reads(current)
               )

      assert sent == %{current | "setpoint" => 7.0} |> put_in(["valves", "v1"], true)
    end

    test "an invalid member, an unknown one and none send nothing" do
      assert {:error, {:invalid, "setpoint: " <> _}} =
               NodeControl.members_payload(@value, [{"setpoint", 700.0}], never_read())

      assert NodeControl.members_payload(@value, [{"nope", 1}], never_read()) ==
               {:error, {:invalid, "Not a member of this parameter"}}

      assert NodeControl.members_payload(@value, [], never_read()) ==
               {:error, {:invalid, "Nothing to set"}}

      assert NodeControl.members_payload(
               @value,
               [{"valves", %{"v1" => true, "v2" => true, "v3" => true}}, {"valves.v1", false}],
               never_read()
             ) == {:error, {:invalid, "Members overlap"}}
    end

    test "an unreadable current value sends nothing" do
      assert NodeControl.members_payload(@value, [{"setpoint", 7.0}], fn -> :error end) ==
               {:error, :unknown_current}
    end
  end

  describe "member_payload" do
    test "all other members optional: only the member is sent, nothing is read" do
      assert NodeControl.member_payload(@valves, "v3", true, never_read()) ==
               {:ok, %{"v3" => true}}
    end

    test "other members required: the current value with the member replaced" do
      current = %{"v1" => false, "v2" => true, "v3" => false}

      assert NodeControl.member_payload(@strict_valves, "v3", true, reads(current)) ==
               {:ok, %{"v1" => false, "v2" => true, "v3" => true}}
    end

    test "a nested member replaces it in the whole value" do
      current = %{
        "valves" => %{"v1" => false, "v2" => true, "v3" => false},
        "pressure" => 1.2,
        "setpoint" => 5.0
      }

      assert {:ok, sent} = NodeControl.member_payload(@value, "valves.v3", true, reads(current))
      assert sent == put_in(current, ["valves", "v3"], true)
    end

    test "an atom-keyed live value is sent with string keys and validates" do
      current = %{valves: %{v1: false, v2: true, v3: false}, pressure: 1.2, setpoint: 5.0}

      assert {:ok, sent} = NodeControl.member_payload(@value, "setpoint", 7.5, reads(current))

      assert sent == %{
               "valves" => %{"v1" => false, "v2" => true, "v3" => false},
               "pressure" => 1.2,
               "setpoint" => 7.5
             }
    end

    test "no current value: nothing is sent" do
      assert NodeControl.member_payload(@strict_valves, "v3", true, fn -> {:error, :timeout} end) ==
               {:error, :unknown_current}

      assert NodeControl.member_payload(@strict_valves, "v3", true, fn -> raise "down" end) ==
               {:error, :unknown_current}
    end

    test "an invalid sibling in the current value: nothing is sent" do
      current = %{
        "valves" => %{"v1" => false, "v2" => true, "v3" => false},
        "pressure" => 250.0,
        "setpoint" => 5.0
      }

      assert {:error, {:invalid_current, message}} =
               NodeControl.member_payload(@value, "valves.v3", true, reads(current))

      assert message =~ "pressure"
    end

    test "a member out of range is refused before anything is read" do
      assert {:error, {:invalid, message}} =
               NodeControl.member_payload(@value, "setpoint", 120.0, never_read())

      assert message =~ "100"
    end

    test "a path the datainfo does not declare is refused" do
      assert {:error, {:invalid, _}} =
               NodeControl.member_payload(@value, "valves.v9", true, never_read())
    end
  end

  describe "command_payload" do
    @string_arg %{"type" => "command", "argument" => %{"type" => "string"}}

    test "a line break in a string argument stays inside the JSON string" do
      assert {:ok, json} = NodeControl.command_payload(@string_arg, "a\nchange other:target 5")
      refute json =~ "\n"
      assert Jason.decode!(json) == "a\nchange other:target 5"
    end

    test "an argument is validated" do
      int_arg = %{"type" => "command", "argument" => %{"type" => "int", "max" => 10}}
      assert NodeControl.command_payload(int_arg, "5") == {:ok, "5"}
      assert {:error, _} = NodeControl.command_payload(int_arg, "50")
      assert {:error, _} = NodeControl.command_payload(int_arg, "5\nchange x:y 1")
    end

    test "a command without an argument sends null, whatever was typed" do
      assert NodeControl.command_payload(%{"type" => "command"}, "x\nchange a:b 1") ==
               {:ok, "null"}

      assert NodeControl.command_payload(%{"type" => "command", "argument" => nil}, nil) ==
               {:ok, "null"}
    end
  end

  test "decode_input reads plain text for strings and JSON otherwise" do
    assert NodeControl.decode_input("hello", %{"type" => "string"}) == {:ok, "hello"}
    assert NodeControl.decode_input("\"hello\"", %{"type" => "string"}) == {:ok, "hello"}
    assert NodeControl.decode_input("1.5", %{"type" => "double"}) == {:ok, 1.5}
    assert {:error, _} = NodeControl.decode_input("x", %{"type" => "double"})
  end
end
