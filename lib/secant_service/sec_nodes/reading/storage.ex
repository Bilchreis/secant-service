defmodule SecantService.SecNodes.Reading.Storage do
  @moduledoc """
  Where a value goes in a `SecantService.SecNodes.Reading`, and how it comes
  back out.

  The parameter's datainfo picks the column. A value that does not fit the
  declared type (a node sending a float for an `int`, say) is not dropped or
  coerced: it is kept as it was sent in `value_json`. Reading a value back
  therefore never needs the datainfo; it is whichever column is set.

  Postgres text and jsonb cannot hold a NUL character. A value containing
  one is stored as its JSON text instead (`%{"type" => ..., "json" => text}`
  in `value_json`), which escapes it as `\\u0000`; qualifiers containing one
  as `%{"$json" => text}`. No SECoP name can be `$json`, but nothing stops a
  node from sending it: such qualifiers are stored as text as well, so they
  can't be mistaken for one. `raw_value/1` and `qualifiers/1` decode them.
  """

  import SecantService.Util, only: [is_node_time: 1]

  alias SecantService.SecNodes.{Parameter, Reading}

  require Logger

  @int_types ["int", "scaled", "enum"]
  # columns that can hold a string, so a NUL character
  @string_columns [:value_text, :value_text_array, :value_json]
  @text_qualifiers "$json"
  @int64 Bitwise.bsl(1, 63)
  # largest integer that still converts to a float
  @max_float_int trunc(1.797_693_134_862_315_7e308)

  @doc "The column for values of a parameter (or a datainfo)."
  def column(%Parameter{datainfo: datainfo}), do: column(datainfo)
  def column(%{"type" => "double"}), do: :value_float
  def column(%{"type" => type}) when type in @int_types, do: :value_int
  def column(%{"type" => "bool"}), do: :value_bool
  def column(%{"type" => "string"}), do: :value_text

  def column(%{"type" => "array", "members" => %{"type" => member}}) do
    case member do
      "double" -> :value_float_array
      m when m in @int_types -> :value_int_array
      "bool" -> :value_bool_array
      "string" -> :value_text_array
      _ -> :value_json
    end
  end

  def column(_datainfo), do: :value_json

  @doc """
  The row to insert for a value the node sent, or nil for a nil value.
  `timestamp` is the node's `t` (Unix seconds) or a `DateTime`.
  """
  def to_row(nil, _parameter, _timestamp, _qualifiers), do: nil

  def to_row(raw, %Parameter{} = parameter, timestamp, qualifiers) do
    {column, value} = place(raw, parameter.datainfo)

    %{
      parameter_id: parameter.id,
      timestamp: to_datetime(timestamp),
      qualifiers: stored_qualifiers(qualifiers || %{})
    }
    |> Map.put(column, value)
  end

  @doc "The value of a reading, as the node sent it."
  def raw_value(%Reading{} = reading) do
    case Enum.find_value(Reading.value_columns(), &value_of(reading, &1)) do
      {:json, %{"type" => _, "json" => text}} when is_binary(text) -> Jason.decode!(text)
      {:json, %{"value" => value}} -> value
      {:json, value} -> value
      {_column, value} -> value
      nil -> nil
    end
  end

  @doc """
  The qualifiers of a reading (or of a row from `to_row/4`), as the node sent
  them but with string names and without `t`. Empty when there were none.
  """
  def qualifiers(%{qualifiers: nil}), do: %{}

  def qualifiers(%{qualifiers: %{@text_qualifiers => text}}) when is_binary(text),
    do: Jason.decode!(text)

  def qualifiers(%{qualifiers: qualifiers}), do: qualifiers

  @doc """
  What makes two readings the same reading: timestamp, column, value and
  qualifiers, as `{timestamp, column, value, qualifiers}`. Works on a row from
  `to_row/4` and on a stored `Reading`; compare two with `same?/2`.
  """
  def fingerprint(%Reading{} = reading) do
    {column, value} =
      case Enum.find_value(Reading.value_columns(), &value_of(reading, &1)) do
        {:json, value} -> {:value_json, value}
        {column, value} -> {column, value}
        nil -> {nil, nil}
      end

    {reading.timestamp, column, value, qualifiers(reading)}
  end

  def fingerprint(%{timestamp: timestamp} = row) do
    column = Enum.find(Reading.value_columns(), &Map.has_key?(row, &1))
    {timestamp, column, column && Map.fetch!(row, column), qualifiers(row)}
  end

  @doc """
  Whether two fingerprints are the same reading. JSON values are compared
  after a JSON round trip (the client decodes struct keys as atoms, the
  database returns strings), and only when the timestamps already match.
  """
  def same?({ts, column, a, a_qualifiers}, {ts, column, b, b_qualifiers}),
    do: same_value?(column, a, b) and a_qualifiers == b_qualifiers

  def same?(_a, _b), do: false

  defp same_value?(:value_json, a, b), do: a == b or normalise(a) == normalise(b)
  defp same_value?(_column, a, b), do: a == b

  defp normalise(value), do: value |> Jason.encode!() |> Jason.decode!()

  @doc "`{values, timestamps_ms}` of a list of readings, for the plots."
  def value_timestamp_lists(readings) do
    {Enum.map(readings, &raw_value/1),
     Enum.map(readings, &DateTime.to_unix(&1.timestamp, :millisecond))}
  end

  @doc "A reading formatted for the history table, with unit."
  def display_value(%Reading{} = reading, %Parameter{datainfo: datainfo}) do
    raw = raw_value(reading)
    unit = datainfo["unit"] || ""

    case {datainfo["type"], raw} do
      {"double", value} when is_number(value) ->
        format_float(datainfo, value * 1.0) |> with_unit(unit)

      {"scaled", value} when is_number(value) ->
        scaled = value * (datainfo["scale"] || 1.0) * 1.0
        format_float(datainfo, scaled) |> with_unit(unit)

      {"enum", value} ->
        enum_name(datainfo["members"], value)

      {"array", values} when is_list(values) ->
        ("[" <> Enum.map_join(values, ", ", &element/1) <> "]") |> with_unit(unit)

      {_type, value} ->
        value |> Jason.encode!() |> with_unit(unit)
    end
  end

  # -- writing -----------------------------------------------------------------

  defp place(raw, datainfo) do
    column = column(datainfo)

    fits? = fits?(column, raw)

    cond do
      (column in @string_columns or not fits?) and nul?(raw) ->
        {:value_json, %{"type" => datainfo["type"], "json" => Jason.encode!(raw)}}

      fits? ->
        {column, cast(column, raw)}

      true ->
        {:value_json, %{"type" => datainfo["type"], "value" => raw}}
    end
  end

  # whether a NUL character is in any string of the value
  defp nul?(v) when is_binary(v), do: :binary.match(v, <<0>>) != :nomatch
  defp nul?(v) when is_list(v), do: Enum.any?(v, &nul?/1)

  # a list, because the node's names may include `__struct__`
  defp nul?(v) when is_map(v),
    do: v |> Map.to_list() |> Enum.any?(fn {k, v} -> nul?(k) or nul?(v) end)

  defp nul?(_v), do: false

  defp fits?(:value_float, v), do: float?(v)
  defp fits?(:value_int, v), do: int64?(v)
  defp fits?(:value_bool, v), do: is_boolean(v)
  defp fits?(:value_text, v), do: is_binary(v)
  defp fits?(:value_float_array, v), do: is_list(v) and Enum.all?(v, &float?/1)
  defp fits?(:value_int_array, v), do: is_list(v) and Enum.all?(v, &int64?/1)
  defp fits?(:value_bool_array, v), do: is_list(v) and Enum.all?(v, &is_boolean/1)
  defp fits?(:value_text_array, v), do: is_list(v) and Enum.all?(v, &is_binary/1)
  defp fits?(:value_json, _v), do: true

  # what a float8 / bigint column can hold; anything else goes to value_json
  defp float?(v), do: is_float(v) or (is_integer(v) and abs(v) <= @max_float_int)
  defp int64?(v), do: is_integer(v) and v >= -@int64 and v < @int64

  defp cast(:value_float, v), do: v * 1.0
  defp cast(:value_float_array, v), do: Enum.map(v, &(&1 * 1.0))
  defp cast(:value_json, v), do: %{"value" => v}
  defp cast(_column, v), do: v

  # nil when there is nothing but t, which most nodes send
  defp stored_qualifiers(qualifiers) when is_map(qualifiers) do
    qualifiers = qualifiers |> string_names() |> Map.delete("t")

    cond do
      qualifiers == %{} ->
        nil

      Map.has_key?(qualifiers, @text_qualifiers) or nul?(qualifiers) ->
        %{@text_qualifiers => Jason.encode!(qualifiers)}

      true ->
        qualifiers
    end
  end

  defp stored_qualifiers(qualifiers), do: %{"unexpected" => inspect(qualifiers)}

  # The client decodes names that exist as atoms to atoms, `__struct__` for
  # one, so the map may look like a struct: it is only read as a list.
  defp string_names(map) when is_map(map),
    do: map |> Map.to_list() |> Map.new(fn {k, v} -> {name(k), string_names(v)} end)

  defp string_names(list) when is_list(list), do: Enum.map(list, &string_names/1)
  defp string_names(value), do: value

  # not to_string/1, which makes "" of nil
  defp name(name) when is_atom(name), do: Atom.to_string(name)
  defp name(name), do: name

  defp to_datetime(%DateTime{} = dt), do: dt

  defp to_datetime(unix) when is_node_time(unix),
    do: DateTime.from_unix!(trunc(unix * 1_000_000), :microsecond)

  defp to_datetime(other), do: fallback_now(other)

  defp fallback_now(timestamp) do
    Logger.warning("Invalid timestamp #{inspect(timestamp)}, using the current time")
    DateTime.utc_now()
  end

  # -- reading -----------------------------------------------------------------

  defp value_of(reading, column) do
    case Map.get(reading, column) do
      nil -> nil
      %Ash.NotLoaded{} -> nil
      value when column == :value_json -> {:json, value}
      value -> {column, value}
    end
  end

  # Restrict node-supplied fmtstr to a single bounded float format specifier
  @safe_float_fmt ~r/\A%[+-]?0?\d{0,2}(\.\d{0,2})?[fFeEgG]\z/

  defp format_float(datainfo, value) do
    fmt = safe_fmtstr(datainfo["fmtstr"])

    try do
      ExPrintf.sprintf(fmt, [value])
    rescue
      _ -> ExPrintf.sprintf("%.6g", [value])
    end
  end

  defp safe_fmtstr(fmt) when is_binary(fmt) do
    if Regex.match?(@safe_float_fmt, fmt), do: fmt, else: "%.6g"
  end

  defp safe_fmtstr(_), do: "%.6g"

  defp with_unit(text, ""), do: text
  defp with_unit(text, unit), do: "#{text} #{unit}"

  defp element(v) when is_number(v) or is_binary(v), do: to_string(v)
  defp element(v), do: Jason.encode!(v)

  defp enum_name(members, value) when is_map(members) and is_integer(value) do
    case Enum.find(members, fn {_name, v} -> v == value end) do
      {name, _} -> name
      nil -> "unknown_#{value}"
    end
  end

  defp enum_name(_members, value), do: "unknown #{Jason.encode!(value)}"
end
