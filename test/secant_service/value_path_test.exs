defmodule SecantService.ValuePathTest do
  @moduledoc "Paths into SECoP values, read and replaced alongside their datainfo."
  use ExUnit.Case, async: true

  alias SecantService.ValuePath

  @bool %{"type" => "bool"}
  @mbar %{"type" => "double", "unit" => "mbar"}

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
      "pressure" => @mbar,
      "composition" => %{"type" => "array", "maxlen" => 4, "members" => %{"type" => "double"}},
      "pos" => %{"type" => "tuple", "members" => [%{"type" => "int"}, %{"type" => "string"}]}
    }
  }

  @stored %{
    "valves" => %{"v1" => false, "v2" => true, "v3" => false},
    "pressure" => 1.2,
    "composition" => [70, 20, 10],
    "pos" => [3, "left"]
  }

  # as a live reading arrives: members that are existing atoms are atom keys
  @live %{
    valves: %{v1: false, v2: true, v3: false},
    pressure: 1.2,
    composition: [70, 20, 10],
    pos: [3, "left"]
  }

  test "parse splits dotted paths" do
    assert ValuePath.parse("valves.v3") == ["valves", "v3"]
    assert ValuePath.parse("") == []
    assert ValuePath.parse(nil) == []
    assert ValuePath.parse(["a"]) == ["a"]
  end

  describe "get" do
    test "struct members, array and tuple elements, stored and live" do
      for value <- [@stored, @live] do
        assert {:ok, false, @bool} = ValuePath.get(value, @value, "valves.v3")
        assert {:ok, 1.2, @mbar} = ValuePath.get(value, @value, "pressure")
        assert {:ok, 10, %{"type" => "double"}} = ValuePath.get(value, @value, "composition.2")
        assert {:ok, "left", %{"type" => "string"}} = ValuePath.get(value, @value, "pos.1")
        assert {:ok, 3, _} = ValuePath.get(value, @value, "pos.f0")
      end
    end

    test "the whole value for an empty path" do
      assert {:ok, @stored, @value} = ValuePath.get(@stored, @value, "")
    end

    test "mismatched shapes give :error" do
      assert ValuePath.get(5, @value, "valves.v3") == :error
      assert ValuePath.get(@stored, @value, "valves.v9") == :error
      assert ValuePath.get(@stored, @value, "composition.3") == :error
      assert ValuePath.get(@stored, @value, "composition.x") == :error
      assert ValuePath.get(@stored, @value, "composition.-1") == :error
      assert ValuePath.get(@stored, @value, "pos.2") == :error
      assert ValuePath.get(@stored, @value, "pressure.x") == :error
      assert ValuePath.get(%{"valves" => 5}, @value, "valves.v1") == :error
      assert ValuePath.get(@stored, %{"type" => "struct"}, "valves") == :error
      assert ValuePath.get(@stored, nil, "valves") == :error
    end

    test "creates no atoms" do
      name = "member_#{System.unique_integer([:positive])}"
      assert ValuePath.get(@live, @value, name) == :error
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end
  end

  test "info reads the datainfo alone" do
    assert ValuePath.info(@value, "valves.v3") == {:ok, @bool}
    assert ValuePath.info(@value, "composition.3") == {:ok, %{"type" => "double"}}
    # past maxlen, and indices written more than one way, address nothing
    assert ValuePath.info(@value, "composition.4") == :error
    assert ValuePath.info(@value, "composition.01") == :error
    assert ValuePath.info(@value, "composition." <> String.duplicate("9", 12)) == :error
    assert ValuePath.info(@value, "pos.f1") == {:ok, %{"type" => "string"}}
    assert ValuePath.info(@value, "") == {:ok, @value}
    assert ValuePath.info(@value, "valves.v9") == :error
    assert ValuePath.info(@value, "pressure.x") == :error
  end

  describe "put" do
    test "replaces a member and keeps the others" do
      live = ValuePath.stringify(@live)
      assert live == @stored

      assert {:ok, updated} = ValuePath.put(live, @value, "valves.v3", true)
      assert updated["valves"] == %{"v1" => false, "v2" => true, "v3" => true}
      assert updated["pressure"] == 1.2

      assert {:ok, %{"composition" => [70, 20, 5]}} =
               ValuePath.put(live, @value, "composition.2", 5)

      assert {:ok, %{"pos" => [4, "left"]}} = ValuePath.put(live, @value, "pos.f0", 4)
    end

    test "sets an optional member the value leaves out" do
      info = %{
        "type" => "struct",
        "members" => %{"pressure" => @mbar, "valve" => @bool},
        "optional" => ["valve"]
      }

      assert ValuePath.put(%{"pressure" => 1.2}, info, "valve", true) ==
               {:ok, %{"pressure" => 1.2, "valve" => true}}

      # a required member missing: the value does not fit
      assert ValuePath.put(%{"valve" => true}, info, "pressure", 2.0) == :error
    end

    test "fails where the path does not fit" do
      assert ValuePath.put(@stored, @value, "composition.7", 1) == :error
      assert ValuePath.put(@stored, @value, "valves.v9", true) == :error
      assert ValuePath.put(nil, @value, "valves.v1", true) == :error
    end
  end

  describe "partial" do
    test "a branch when every sibling along the path is optional" do
      assert ValuePath.partial(@valves, "v3", true) == {:ok, %{"v3" => true}}
    end

    test "the whole value when a sibling is required" do
      assert ValuePath.partial(@strict_valves, "v3", true) == :full
    end

    test "every level counts" do
      outer = %{
        "type" => "struct",
        "members" => %{"valves" => @valves, "pressure" => @mbar},
        "optional" => ["pressure"]
      }

      assert ValuePath.partial(outer, "valves.v3", true) == {:ok, %{"valves" => %{"v3" => true}}}

      # `pressure` required at the outer level
      assert ValuePath.partial(%{outer | "optional" => []}, "valves.v3", true) == :full
      # `valves` optional members, but the outer value does not allow leaving `pressure` out
      assert ValuePath.partial(@value, "valves.v3", true) == :full
    end

    test "through a tuple or array the whole value is sent" do
      tuple = %{"type" => "tuple", "members" => [@bool, @bool]}
      assert ValuePath.partial(tuple, "0", true) == :full
      assert ValuePath.partial(%{"type" => "array", "members" => @bool}, "0", true) == :full
    end

    test "an empty path is the whole value" do
      assert ValuePath.partial(@value, "", @stored) == {:ok, @stored}
    end
  end
end
