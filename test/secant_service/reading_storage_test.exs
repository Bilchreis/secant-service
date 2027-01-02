defmodule SecantService.ReadingStorageTest do
  @moduledoc """
  Every SECoP type is stored in its column and comes back as the node sent
  it; a value that does not fit its declared type is kept, not dropped.
  """
  use SecantService.DataCase, async: true

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading
  alias SecantService.SecNodes.Reading.Storage

  @int %{"type" => "int"}
  @double %{"type" => "double"}

  # {datainfo, value as the node sent it (after JSON decoding), column}
  @cases [
    {@double, 21.5, :value_float},
    {@double, 3, :value_float},
    {@int, -7, :value_int},
    {%{"type" => "scaled", "scale" => 0.1}, 215, :value_int},
    {%{"type" => "enum", "members" => %{"off" => 0, "on" => 1}}, 1, :value_int},
    {%{"type" => "bool"}, false, :value_bool},
    {%{"type" => "string"}, "  padded and ünicode  ", :value_text},
    {%{"type" => "string"}, "", :value_text},
    {%{"type" => "array", "members" => @double}, [1.5, -2.0e-9, 0.0], :value_float_array},
    {%{"type" => "array", "members" => @int}, [1, 2, 3], :value_int_array},
    {%{"type" => "array", "members" => %{"type" => "bool"}}, [true, false], :value_bool_array},
    {%{"type" => "array", "members" => %{"type" => "string"}}, ["a", "", " b"],
     :value_text_array},
    {%{"type" => "array", "members" => %{"type" => "array", "members" => @int}}, [[1, 2], [3]],
     :value_json},
    {%{"type" => "struct", "members" => %{"x" => @double, "value" => @int}},
     %{"x" => 1.5, "value" => 2}, :value_json},
    {%{"type" => "tuple", "members" => [@int, %{"type" => "string"}]}, [1, "a"], :value_json},
    {%{"type" => "blob", "maxbytes" => 8}, "AAEC", :value_json},
    {%{"type" => "matrix", "names" => ["x"], "maxlen" => [2]}, %{"len" => [2], "blob" => "AAA="},
     :value_json},
    # does not fit the declared type: kept as sent
    {@int, 2.5, :value_json},
    {%{"type" => "array", "members" => @double}, [1.0, "oops"], :value_json}
  ]

  test "each type goes to its column and reads back as sent" do
    for {datainfo, value, column} <- @cases do
      parameter = generate(parameter(datainfo: datainfo))
      row = Storage.to_row(value, parameter, 1_700_000_000.5, %{e: 0.01})

      assert Map.has_key?(row, column), "#{inspect(value)} should go to #{column}"
      assert %Ash.BulkResult{status: :success} = SecNodes.insert_readings([row])

      assert [reading] = SecNodes.readings!(parameter.id)
      expected = if column == :value_float, do: value * 1.0, else: value
      assert Storage.raw_value(reading) == expected, "#{inspect(datainfo)}: #{inspect(value)}"
      assert reading.timestamp == ~U[2023-11-14 22:13:20.500000Z]
      assert Storage.same?(Storage.fingerprint(reading), Storage.fingerprint(row))
    end
  end

  test "struct keys decoded as atoms by the client are stored as strings" do
    parameter =
      generate(parameter(datainfo: %{"type" => "struct", "members" => %{"x" => @double}}))

    row = Storage.to_row(%{x: 1.5}, parameter, 1_700_000_000.0, %{})
    SecNodes.insert_readings([row])

    assert [reading] = SecNodes.readings!(parameter.id)
    assert Storage.raw_value(reading) == %{"x" => 1.5}
    assert Storage.same?(Storage.fingerprint(reading), Storage.fingerprint(row))
  end

  test "one batch can hold readings of different columns" do
    float = generate(parameter(datainfo: @double))
    text = generate(parameter(datainfo: %{"type" => "string"}))
    spectrum = generate(parameter(datainfo: %{"type" => "array", "members" => @double}))

    rows = [
      Storage.to_row(1.5, float, 1_700_000_000.0, %{}),
      Storage.to_row("on", text, 1_700_000_000.0, %{}),
      Storage.to_row([1.0, 2.0], spectrum, 1_700_000_000.0, %{})
    ]

    assert %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

    assert [[1.5], ["on"], [[1.0, 2.0]]] ==
             Enum.map([float, text, spectrum], fn p ->
               p.id |> SecNodes.readings!() |> Enum.map(&Storage.raw_value/1)
             end)
  end

  test "latest_readings: newest per parameter, the last stored on a tie, none for no readings" do
    a = generate(parameter(datainfo: @double))
    b = generate(parameter(datainfo: @double))
    empty = generate(parameter(datainfo: @double))

    SecNodes.insert_readings([
      Storage.to_row(1.0, a, 1_700_000_000.0, %{}),
      Storage.to_row(2.0, a, 1_700_000_005.0, %{}),
      Storage.to_row(3.0, b, 1_700_000_005.0, %{})
    ])

    # same timestamp, different value: both stored, the later one is "last"
    SecNodes.insert_readings([Storage.to_row(4.0, b, 1_700_000_005.0, %{})])

    latest = SecNodes.latest_readings([a.id, b.id, empty.id])

    assert Storage.raw_value(latest[a.id]) == 2.0
    assert Storage.raw_value(latest[b.id]) == 4.0
    refute Map.has_key?(latest, empty.id)
    assert SecNodes.latest_readings([]) == %{}
  end

  test "qualifiers are stored, except t" do
    p = generate(parameter(datainfo: @double))

    SecNodes.insert_readings([
      Storage.to_row(1.0, p, 1_700_000_000.0, %{t: 1_700_000_000.0, e: 0.01})
    ])

    assert [%{qualifiers: %{"e" => 0.01} = qualifiers}] = SecNodes.readings!(p.id)
    refute Map.has_key?(qualifiers, "t")
  end

  test "any qualifier reads back as the node sent it" do
    p = generate(parameter(datainfo: @double))

    for {sent, expected} <- [
          {%{"e" => %{"x" => 0.1, "y" => 0.2}}, %{"e" => %{"x" => 0.1, "y" => 0.2}}},
          {%{"_source" => "pt100", "_raw" => [1, 2.5, nil], "_state" => %{"ok" => true}},
           %{"_source" => "pt100", "_raw" => [1, 2.5, nil], "_state" => %{"ok" => true}}},
          # neither standard nor custom
          {%{"note" => "calibrated"}, %{"note" => "calibrated"}},
          # names the client knows as atoms
          {%{e: 0.1, _state: %{ok: [%{ok: 1}]}},
           %{"e" => 0.1, "_state" => %{"ok" => [%{"ok" => 1}]}}},
          # NUL characters
          {%{"_a\u0000" => 1, "e" => 0.1}, %{"_a\u0000" => 1, "e" => 0.1}},
          {%{"_a" => %{"b" => ["\u0000"]}}, %{"_a" => %{"b" => ["\u0000"]}}},
          {%{"a\u0000": 1}, %{"a\u0000" => 1}},
          # names this module or Elixir uses
          {%{"_json" => "abc", "e" => 0.01}, %{"_json" => "abc", "e" => 0.01}},
          {%{"$json" => "abc"}, %{"$json" => "abc"}},
          {%{"$json": "[1]", e: 0.01}, %{"$json" => "[1]", "e" => 0.01}},
          {%{"$json" => 5}, %{"$json" => 5}},
          {%{"_a" => %{"$json" => "abc"}}, %{"_a" => %{"$json" => "abc"}}},
          {%{"__struct__" => "Elixir.Date"}, %{"__struct__" => "Elixir.Date"}},
          {%{nil => 1, _a: %{nil => 1}}, %{"nil" => 1, "_a" => %{"nil" => 1}}},
          # with nil or a boolean, Elixir takes the map for a struct
          {%{__struct__: nil, e: 0.1}, %{"__struct__" => nil, "e" => 0.1}},
          {%{__struct__: true, _b: "a\u0000"}, %{"__struct__" => true, "_b" => "a\u0000"}},
          {%{__struct__: "x", _b: %{__struct__: 1}},
           %{"__struct__" => "x", "_b" => %{"__struct__" => 1}}}
        ] do
      row = Storage.to_row(1.0, p, 1_700_000_000.0, Map.put(sent, "t", 1_700_000_000.0))
      assert Storage.qualifiers(row) == expected

      assert %Ash.BulkResult{status: :success} = SecNodes.insert_readings([row])
      reading = SecNodes.latest_readings([p.id])[p.id]
      assert Storage.qualifiers(reading) == expected
      assert Storage.same?(Storage.fingerprint(reading), Storage.fingerprint(row))
    end
  end

  test "no qualifiers are stored as NULL, and read back empty, as is an older row's {}" do
    p = generate(parameter(datainfo: @double))
    row = Storage.to_row(1.0, p, 1_700_000_000.0, %{t: 1_700_000_000.0})

    SecNodes.insert_readings([row, %{row | qualifiers: %{}}])

    assert [%{qualifiers: nil} = new, %{qualifiers: older_qualifiers} = older] =
             SecNodes.readings!(p.id)

    assert older_qualifiers == %{}
    assert Storage.qualifiers(new) == %{}
    assert Storage.qualifiers(older) == %{}
    assert Storage.same?(Storage.fingerprint(new), Storage.fingerprint(older))
  end

  test "readings that differ in a qualifier are not the same" do
    p = generate(parameter(datainfo: @double))
    [a, b, none] = for q <- [%{e: 0.1}, %{e: 0.2}, %{}], do: Storage.to_row(1.0, p, 5.0, q)

    refute Storage.same?(Storage.fingerprint(a), Storage.fingerprint(b))
    refute Storage.same?(Storage.fingerprint(a), Storage.fingerprint(none))
  end

  test "values and qualifiers with a NUL character are stored as sent" do
    for {datainfo, value} <- [
          {%{"type" => "string"}, "a\u0000b"},
          {%{"type" => "array", "members" => %{"type" => "string"}}, ["ok", "\u0000"]},
          {%{"type" => "struct", "members" => %{"s" => %{"type" => "string"}}},
           %{"s" => "x\u0000"}}
        ] do
      p = generate(parameter(datainfo: datainfo))
      row = Storage.to_row(value, p, 1_700_000_000.0, %{"note" => "q\u0000"})

      assert %Ash.BulkResult{status: :success} = SecNodes.insert_readings([row])
      assert [reading] = SecNodes.readings!(p.id)
      assert Storage.raw_value(reading) == value
      assert Storage.same?(Storage.fingerprint(reading), Storage.fingerprint(row))
      assert Storage.qualifiers(reading) == %{"note" => "q\u0000"}
    end
  end

  test "values a column can't hold are kept in value_json" do
    huge = Bitwise.bsl(1, 70)
    p = generate(parameter(datainfo: @int))
    row = Storage.to_row(huge, p, 1_700_000_000.0, %{})

    assert Map.has_key?(row, :value_json)
    SecNodes.insert_readings([row])
    assert [reading] = SecNodes.readings!(p.id)
    assert Storage.raw_value(reading) == huge
  end

  test "json_float8 reads a number float8 can hold, and nothing else" do
    zeros = String.duplicate("0", 400)

    for {json, expected} <- [
          {"3", 3.0},
          {"-0.30000000000000004", -0.30000000000000004},
          {"0", 0.0},
          {"1.7976931348623157e308", 1.797_693_134_862_315_7e308},
          {"1" <> zeros, nil},
          {"-1" <> zeros, nil},
          {"1e-400", nil},
          {~s("5"), nil},
          {~s("NaN"), nil},
          {"true", nil},
          {"null", nil},
          {"[1]", nil},
          {~s({"a": 1}), nil},
          {nil, nil}
        ] do
      assert %{rows: [[value]]} = Repo.query!("SELECT json_float8($1::text::jsonb)", [json])
      assert value == expected, "#{json} read as #{inspect(value)}"
    end
  end

  describe "the history table (AshPagify over :for_parameter)" do
    setup do
      p = generate(parameter(datainfo: @double))

      SecNodes.insert_readings(
        for {v, i} <- Enum.with_index([3.0, 1.0, 2.0]) do
          Storage.to_row(v, p, 1_700_000_000.0 + i, %{})
        end
      )

      {:ok, parameter: p}
    end

    defp page(parameter, order_by) do
      {:ok, {readings, meta}} =
        AshPagify.validate_and_run(
          Reading,
          %{limit: 20, page: 1, order_by: order_by},
          [action: :for_parameter],
          %{parameter_id: parameter.id}
        )

      {Enum.map(readings, &Storage.raw_value/1), meta.total_count}
    end

    test "newest first", %{parameter: p} do
      assert page(p, ["-timestamp"]) == {[2.0, 1.0, 3.0], 3}
    end

    test "sorted by the parameter's value column", %{parameter: p} do
      assert page(p, [Atom.to_string(Storage.column(p))]) == {[1.0, 2.0, 3.0], 3}
    end
  end

  test "the column is chosen from the datainfo" do
    assert Storage.column(@double) == :value_float
    assert Storage.column(%{"type" => "scaled"}) == :value_int

    assert Storage.column(%{"type" => "array", "members" => %{"type" => "enum"}}) ==
             :value_int_array

    assert Storage.column(%{"type" => "struct"}) == :value_json
    assert Storage.column(%{}) == :value_json
  end

  test "display_value rejects unsafe or malformed node fmtstr values" do
    reading = %Reading{value_float: 3.14159}

    for bad_fmt <- ["%s%s", "%99999999f", "%d", "hello %f %f"] do
      param = %SecantService.SecNodes.Parameter{
        datainfo: %{"type" => "double", "fmtstr" => bad_fmt, "unit" => "K"}
      }

      assert Storage.display_value(reading, param) == "3.14159 K"
    end

    good = %SecantService.SecNodes.Parameter{
      datainfo: %{"type" => "double", "fmtstr" => "%.2f", "unit" => "K"}
    }

    assert Storage.display_value(reading, good) == "3.14 K"
  end
end
