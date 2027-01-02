defmodule SecantServiceWeb.ValueFormatTest do
  use ExUnit.Case, async: true

  alias SecantService.Util
  alias SecantServiceWeb.ValueFormat

  test "reading/2 has no more digits than are of use" do
    for {value, shown} <- [
          {9.977031, "9.977"},
          {293.150412, "293.15"},
          {1013.24999, "1013.2"},
          {54_321.6789, "54322.0"},
          {-45.12345, "-45.123"},
          {0.1234567, "0.1235"},
          {0.0012345678, "0.001235"},
          {0.99999, "1.0"},
          {99_999.99999999999, "100000.0"},
          {-99_999.99999999999, "-100000.0"},
          {3.0, "3.0"},
          {0.0, "0.0"},
          {1.23456e-7, "1.2346e-7"},
          {12.34 * 100_000, "1.234e+6"},
          {101_325.0, "1.0133e+5"},
          {123_456_789, "123456789"},
          {nil, "—"}
        ],
        do: assert(ValueFormat.reading(value) == shown)
  end

  test "reading/2 keeps the node's own number of decimals" do
    assert ValueFormat.reading(9.977031, %{"fmtstr" => "%.1f"}) == "10.0"
    assert ValueFormat.reading(9.977031, %{"fmtstr" => "%.5f"}) == "9.97703"
    assert ValueFormat.reading(9.977031, %{"fmtstr" => "%.6g"}) == "9.977"
    assert ValueFormat.reading(9.977031, %{"fmtstr" => "%s; %d"}) == "9.977"
  end

  test "reading/2 of a number too large for the node's format" do
    assert ValueFormat.reading(1.0e300, %{"fmtstr" => "%.2f"}) == "1.0e+300"
    assert ValueFormat.reading(123_456.78, %{"fmtstr" => "%.1f"}) == "123456.8"
    assert ValueFormat.reading(0.0, %{"fmtstr" => "%.2f"}) == "0.00"
  end

  test "number/1 has all digits, but not the noise of a 32 bit float" do
    for {value, shown} <- [
          {123_456.78, "123456.78"},
          {101_325.0, "101325.0"},
          {9.977031230926514, "9.977031"},
          {0.10000000149011612, "0.1"},
          {0.0012345678, "0.001234568"},
          {1.234567e-5, "1.234567e-5"},
          {1.0e-4, "1.0e-4"},
          {2.0e15, "2.0e+15"},
          {-0.5, "-0.5"},
          {0.0, "0.0"}
        ],
        do: assert(ValueFormat.number(value) == shown)

    assert ValueFormat.limits(%{"type" => "double", "max" => 123_456.78}) == "≤ 123456.78"
  end

  test "closer?/3 compares numbers only" do
    assert ValueFormat.closer?("9.977031 K", "9.977 K", 9.977031)
    refute ValueFormat.closer?("9.977 K", "9.977 K", 9.977031)
    assert ValueFormat.closer?("1.0", "—", 1.0)
    refute ValueFormat.closer?("purge", "purge", 1)
  end

  test "limits/1 has the decimals of the node" do
    info = %{"type" => "double", "min" => 1.23456781, "max" => 1.23456789, "fmtstr" => "%.8f"}
    assert ValueFormat.limits(info) == "1.23456781 … 1.23456789"
    assert ValueFormat.limits(%{"type" => "int", "min" => 0, "max" => 5}) == "0 … 5"

    assert ValueFormat.limits(%{"type" => "double", "min" => 0.0, "max" => 100.0}) ==
             "0.0 … 100.0"
  end

  test "exact_title/3 is what the text on screen leaves out" do
    kelvin = %{"type" => "double", "unit" => "K"}
    assert ValueFormat.exact_title(9.977031, kelvin, "9.977 K") == "9.977031 K"
    assert ValueFormat.exact_title(9.9, kelvin, "9.9 K") == nil
    assert ValueFormat.exact_title(nil, kelvin, "—") == nil
    assert ValueFormat.exact_title("text", %{"type" => "string"}, "text") == nil

    list = %{"type" => "array", "members" => kelvin}
    struct = %{"type" => "struct", "members" => %{"t" => kelvin}}
    exact = fn raw, info -> ValueFormat.exact_title(raw, info, ValueFormat.short(raw, info)) end
    assert exact.([1.0, 9.977031], list) == "[1.0 K, 9.977031 K]"
    assert exact.(%{"t" => 9.977031}, struct) == "{t: 9.977031 K}"
    assert exact.([1.0, 2.5], list) == nil

    # the node shows more digits than `number/1`, or none are missing
    assert exact.(100_000.0, kelvin) == nil
    assert exact.(1.0, Map.put(kelvin, "fmtstr", "%.2f")) == nil
    assert exact.(10.0, Map.put(kelvin, "fmtstr", "%.0f")) == nil
    assert exact.(1.23456789, Map.put(kelvin, "fmtstr", "%.8f")) == nil
    assert exact.(100.25, Map.put(kelvin, "fmtstr", "%.0f")) == "100.25 K"
  end

  describe "enum_class/1" do
    test "a code has the hue it has in the plots, also a negative one" do
      pairs =
        for code <- -45..45 do
          info = SecantService.PlotDB.DTypes.Enum.enum_int_to_info(%{"m" => code})
          {ValueFormat.enum_class(code), info[to_string(code)].color}
        end

      hues = length(Enum.uniq(pairs))
      assert hues == pairs |> Enum.uniq_by(&elem(&1, 0)) |> length()
      assert hues == pairs |> Enum.uniq_by(&elem(&1, 1)) |> length()
      # neighbours differ on both sides of zero
      refute ValueFormat.enum_class(-1) == ValueFormat.enum_class(1)
    end
  end

  describe "short/3" do
    test "shortens numbers, unless all their digits are wanted" do
      datainfo = %{
        "type" => "tuple",
        "members" => [%{"type" => "double", "unit" => "K"}, %{"type" => "int"}]
      }

      assert ValueFormat.short([9.977031, 7], datainfo) == "(9.977 K, 7)"
      assert ValueFormat.short([9.977031, 7], datainfo, :exact) == "(9.977031 K, 7)"
    end

    test "numbers carry their unit" do
      assert ValueFormat.short(12.5, %{"type" => "double", "unit" => "mln/min"}) == "12.5 mln/min"
      assert ValueFormat.short(3, %{"type" => "int"}) == "3"
    end

    test "enums show the member name" do
      datainfo = %{"type" => "enum", "members" => %{"closed" => 0, "open" => 1}}
      assert ValueFormat.short(1, datainfo) == "open"
      assert ValueFormat.short(7, datainfo) == "7"
    end

    test "structs read atom or string keys" do
      datainfo = %{
        "type" => "struct",
        "members" => %{"flow" => %{"type" => "double", "unit" => "ml/min"}}
      }

      assert ValueFormat.short(%{flow: 2.0}, datainfo) == "{flow: 2.0 ml/min}"
      assert ValueFormat.short(%{"flow" => 2.0}, datainfo) == "{flow: 2.0 ml/min}"
    end

    test "long arrays are summarised" do
      datainfo = %{"type" => "array", "members" => %{"type" => "double"}}

      assert ValueFormat.short(Enum.to_list(1..100) |> Enum.map(&(&1 * 1.0)), datainfo) ==
               "array · 100 items"
    end

    test "nil is a dash" do
      assert ValueFormat.short(nil, %{"type" => "double"}) == "—"
    end
  end

  test "limits/1 describes the allowed range" do
    assert ValueFormat.limits(%{"type" => "double", "min" => 0.0, "max" => 200.0}) ==
             "0.0 … 200.0"

    assert ValueFormat.limits(%{"type" => "double", "min" => 0.0}) == "≥ 0.0"
    assert ValueFormat.limits(%{"type" => "string"}) == nil
  end

  test "type_label/1 names nested types" do
    assert ValueFormat.type_label(%{"type" => "array", "members" => %{"type" => "double"}}) ==
             "array<double>"

    assert ValueFormat.type_label(%{"type" => "struct", "members" => %{"a" => %{}, "b" => %{}}}) ==
             "struct{2}"
  end

  test "spectrum/2 thins to min/max points and keeps peaks and dips" do
    values =
      for i <- 0..9_999 do
        cond do
          i == 5_000 -> 10.0
          i == 7_000 -> -3.0
          true -> 0.0
        end
      end

    {points, lo, hi} = ValueFormat.spectrum(values, 100)

    assert {lo, hi} == {-3.0, 10.0}
    assert length(points) <= 100
    assert [5_000, 10.0] in points
    assert [7_000, -3.0] in points
    assert points == Enum.sort(points)
  end

  test "spectrum/2 passes short arrays through" do
    assert ValueFormat.spectrum([1, 2.5, nil, 3]) == {[[0, 1], [1, 2.5], [3, 3]], 1, 3}
  end

  test "display_name/1 keeps existing capitals" do
    assert Util.display_name("MFC_group_1") == "MFC Group 1"
    assert Util.display_name("massflow_contr1") == "Massflow Contr1"
    assert Util.display_name("_pressure") == "Pressure"
  end
end
