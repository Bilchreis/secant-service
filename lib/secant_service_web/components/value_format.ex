defmodule SecantServiceWeb.ValueFormat do
  @moduledoc """
  Pure helpers that turn SECoP values and datainfo into short display
  strings. Shared by the live dashboard and the data browser.
  """

  import SecantService.Util, only: [is_number_type: 1]

  alias SecantService.EnumColour
  alias SecantService.PlotDB.Thinning

  # the most significant digits, and decimals from 1 upwards, of a reading on
  # screen: 9.978, 293.15, 0.01234
  @digits 5
  @decimals 3

  # of a number with all its digits: a 32 bit float has about seven, and what
  # follows them is noise
  @all_digits 7
  # from here on in exponent notation: fixed decimals get too long to print
  @fixed_below 1.0e15

  @doc """
  A reading as it is shown (no unit): with no more than #{@digits} significant
  digits and #{@decimals} decimals, below 1 with #{@digits - 1} significant ones; what is
  before the decimal point is never cut, up to 100000. Larger ones, and those
  below 0.001, are in exponent notation. In the format of the node when its
  datainfo has one with a fixed number of decimals (`fmtstr`, `"%.3f"`).
  `number/1` has all digits.
  """
  def reading(val, datainfo \\ nil)

  def reading(val, datainfo) when is_float(val) do
    magnitude = abs(val)

    cond do
      val == 0.0 and decimals(datainfo) == nil -> number(val)
      decimals = magnitude < @fixed_below && decimals(datainfo) -> fixed(val, decimals)
      magnitude >= 100_000 or magnitude < 0.001 -> scientific(val, @digits)
      true -> val |> Float.round(shown_decimals(magnitude)) |> number()
    end
  end

  def reading(val, _datainfo), do: number(val)

  defp shown_decimals(magnitude) do
    decimals = @digits - 1 - floor(:math.log10(magnitude))
    # just below 100000 the logarithm rounds to 5
    if magnitude < 1, do: decimals - 1, else: decimals |> min(@decimals) |> max(0)
  end

  defp decimals(%{"fmtstr" => <<"%.", d, "f">>}) when d in ?0..?9, do: d - ?0
  defp decimals(_datainfo), do: nil

  @doc """
  A number with all its digits (no unit): six decimals, and below 1 at least
  seven significant digits. In exponent notation, with as many, below 0.001 and
  from 1e15 on.
  """
  def number(nil), do: "—"
  def number(val) when is_integer(val), do: Integer.to_string(val)
  def number(val) when val == 0.0, do: "0.0"

  def number(val) when is_float(val) do
    magnitude = abs(val)

    cond do
      magnitude >= @fixed_below or magnitude < 0.001 -> scientific(val, @all_digits)
      magnitude < 1 -> val |> fixed(@all_digits - 1 - floor(:math.log10(magnitude))) |> trim()
      true -> val |> fixed(@all_digits - 1) |> trim()
    end
  end

  def number(val), do: to_string(val)

  defp fixed(val, decimals), do: :erlang.float_to_binary(val, decimals: decimals)

  defp scientific(val, digits) do
    [mantissa, exponent] =
      :io_lib.format("~.*e", [digits, val]) |> to_string() |> String.split("e")

    trim(mantissa) <> "e" <> exponent
  end

  # without the zeros at the end, but for one after the point
  defp trim(text) do
    case trim_trailing_zeros(text, byte_size(text)) do
      0 ->
        ""

      len ->
        trimmed = binary_part(text, 0, len)
        if :binary.last(trimmed) == ?., do: trimmed <> "0", else: trimmed
    end
  end

  defp trim_trailing_zeros(text, len) when len > 0 do
    if :binary.at(text, len - 1) == ?0,
      do: trim_trailing_zeros(text, len - 1),
      else: len
  end

  defp trim_trailing_zeros(_text, 0), do: 0

  @doc """
  What the tooltip of a value adds to `shown`, its text on screen: all digits,
  or nil when these are there already.
  """
  def exact_title(raw, datainfo, shown) do
    text = short(raw, datainfo, :exact)
    if text != shown, do: text
  end

  # the reading as it is when no digits are missing there: "1.00 K" says no
  # less than "1.0 K", and a node can ask for more decimals than `number/1` has
  defp exact(val, datainfo) do
    reading = reading(val, datainfo)
    number = number(val)
    if closer?(number, reading, val), do: number, else: reading
  end

  @doc "Whether the number at the start of `text` is closer to `val` than that of `other`."
  def closer?(text, other, val) when is_number(val) do
    case {Float.parse(text), Float.parse(other)} do
      {{number, _}, {other, _}} -> abs(number - val) < abs(other - val)
      {{_number, _}, :error} -> true
      _ -> false
    end
  end

  def closer?(_text, _other, _val), do: false

  # Literal, as Tailwind reads them from this file.
  @enum_classes %{
    slate:
      "bg-slate-100 text-slate-800 dark:bg-slate-800/50 dark:text-slate-300 border-slate-300 dark:border-slate-700",
    blue:
      "bg-blue-100 text-blue-800 dark:bg-blue-900/50 dark:text-blue-300 border-blue-300 dark:border-blue-800",
    teal:
      "bg-teal-100 text-teal-800 dark:bg-teal-900/50 dark:text-teal-300 border-teal-300 dark:border-teal-800",
    purple:
      "bg-purple-100 text-purple-800 dark:bg-purple-900/50 dark:text-purple-300 border-purple-300 dark:border-purple-800",
    pink:
      "bg-pink-100 text-pink-800 dark:bg-pink-900/50 dark:text-pink-300 border-pink-300 dark:border-pink-800",
    cyan:
      "bg-cyan-100 text-cyan-800 dark:bg-cyan-900/50 dark:text-cyan-300 border-cyan-300 dark:border-cyan-800",
    lime:
      "bg-lime-100 text-lime-800 dark:bg-lime-900/50 dark:text-lime-300 border-lime-300 dark:border-lime-800",
    indigo:
      "bg-indigo-100 text-indigo-800 dark:bg-indigo-900/50 dark:text-indigo-300 border-indigo-300 dark:border-indigo-800",
    fuchsia:
      "bg-fuchsia-100 text-fuchsia-800 dark:bg-fuchsia-900/50 dark:text-fuchsia-300 border-fuchsia-300 dark:border-fuchsia-800",
    sky:
      "bg-sky-100 text-sky-800 dark:bg-sky-900/50 dark:text-sky-300 border-sky-300 dark:border-sky-800",
    violet:
      "bg-violet-100 text-violet-800 dark:bg-violet-900/50 dark:text-violet-300 border-violet-300 dark:border-violet-800",
    emerald:
      "bg-emerald-100 text-emerald-800 dark:bg-emerald-900/50 dark:text-emerald-300 border-emerald-300 dark:border-emerald-800",
    zinc:
      "bg-zinc-100 text-zinc-800 dark:bg-zinc-800/50 dark:text-zinc-300 border-zinc-300 dark:border-zinc-700",
    stone:
      "bg-stone-100 text-stone-800 dark:bg-stone-800/50 dark:text-stone-300 border-stone-300 dark:border-stone-700",
    green:
      "bg-green-100 text-green-800 dark:bg-green-900/50 dark:text-green-300 border-green-300 dark:border-green-800",
    yellow:
      "bg-yellow-100 text-yellow-800 dark:bg-yellow-900/50 dark:text-yellow-300 border-yellow-300 dark:border-yellow-800",
    orange:
      "bg-orange-100 text-orange-800 dark:bg-orange-900/50 dark:text-orange-300 border-orange-300 dark:border-orange-800",
    amber:
      "bg-amber-100 text-amber-800 dark:bg-amber-900/50 dark:text-amber-300 border-amber-300 dark:border-amber-800",
    red:
      "bg-red-100 text-red-800 dark:bg-red-900/50 dark:text-red-300 border-red-300 dark:border-red-800",
    rose:
      "bg-rose-100 text-rose-800 dark:bg-rose-900/50 dark:text-rose-300 border-rose-300 dark:border-rose-800"
  }

  @doc "Colour classes (background, text, border) for an enum member code."
  def enum_class(code) when is_integer(code),
    do: Map.fetch!(@enum_classes, EnumColour.hue(code))

  def enum_class(_), do: "border-line text-muted"

  def enum?(%{"type" => "enum"}), do: true
  def enum?(_), do: false

  def unit(%{"unit" => unit}) when is_binary(unit), do: unit
  def unit(_), do: ""

  def numeric?(%{"type" => type}), do: is_number_type(type)
  def numeric?(_), do: false

  def numeric_array?(%{"type" => "array", "members" => %{"type" => type}}),
    do: is_number_type(type)

  def numeric_array?(_), do: false

  @doc "Name of an enum member for a raw integer value."
  def enum_name(raw, %{"members" => members}) when is_map(members) do
    case Enum.find(members, fn {_name, val} -> val == raw end) do
      {name, _} -> name
      nil -> to_string(raw)
    end
  end

  def enum_name(raw, _), do: to_string(raw)

  @doc "Text with a line-break opportunity after each underscore, for long identifiers."
  def breakable(text) do
    text
    |> to_string()
    |> String.split("_")
    |> Enum.map(&Phoenix.HTML.html_escape/1)
    |> Enum.intersperse({:safe, "_<wbr>"})
  end

  @doc """
  One-line rendering of any value, used in compact places: numbers as
  `reading/2`, or with all their digits (`:exact`), as in a tooltip or for
  what was sent.
  """
  def short(raw, datainfo, digits \\ :reading)

  def short(nil, _datainfo, _digits), do: "—"

  def short(raw, %{"type" => type} = datainfo, digits) when is_number_type(type) do
    text = if digits == :exact, do: exact(raw, datainfo), else: reading(raw, datainfo)
    String.trim("#{text} #{unit(datainfo)}")
  end

  def short(raw, %{"type" => "enum"} = datainfo, _digits), do: enum_name(raw, datainfo)
  def short(raw, %{"type" => "bool"}, _digits), do: to_string(raw)
  def short(raw, %{"type" => "string"}, _digits) when is_binary(raw), do: raw

  def short(raw, %{"type" => "array"} = datainfo, digits) when is_list(raw) do
    if length(raw) <= 6 do
      "[" <> Enum.map_join(raw, ", ", &short(&1, datainfo["members"], digits)) <> "]"
    else
      "array · #{length(raw)} items"
    end
  end

  def short(raw, %{"type" => "tuple", "members" => members}, digits) when is_list(raw) do
    "(" <>
      (raw
       |> Enum.zip(members)
       |> Enum.map_join(", ", fn {v, info} -> short(v, info, digits) end)) <> ")"
  end

  def short(raw, %{"type" => "struct", "members" => members}, digits) when is_map(raw) do
    "{" <>
      Enum.map_join(members, ", ", fn {name, info} ->
        "#{name}: #{short(member(raw, name), info, digits)}"
      end) <>
      "}"
  end

  def short(raw, _, _digits), do: SecantService.Util.short_inspect(raw, 80)

  @doc "Reads a struct member regardless of whether keys are atoms or strings."
  def member(value, name) when is_map(value) do
    case Map.fetch(value, name) do
      {:ok, v} ->
        v

      :error ->
        Enum.find_value(value, fn {k, v} -> if to_string(k) == name, do: v end)
    end
  end

  def member(_, _), do: nil

  @doc "Short type label, e.g. `double`, `array<double>`, `struct{6}`."
  def type_label(%{"type" => "array", "members" => members}), do: "array<#{type_label(members)}>"

  def type_label(%{"type" => "struct", "members" => m}) when is_map(m),
    do: "struct{#{map_size(m)}}"

  def type_label(%{"type" => "tuple", "members" => m}) when is_list(m), do: "tuple(#{length(m)})"
  def type_label(%{"type" => type}), do: type
  def type_label(_), do: "?"

  @doc "Allowed range from datainfo, or nil."
  def limits(%{"type" => type} = datainfo) when is_number_type(type) do
    case {datainfo["min"], datainfo["max"]} do
      {nil, nil} -> nil
      {min, nil} -> "≥ #{exact(min, datainfo)}"
      {nil, max} -> "≤ #{exact(max, datainfo)}"
      {min, max} -> "#{exact(min, datainfo)} … #{exact(max, datainfo)}"
    end
  end

  def limits(%{"type" => "array"} = datainfo) do
    case {datainfo["minlen"], datainfo["maxlen"]} do
      {nil, nil} -> nil
      {min, max} -> "#{min || 0} … #{max} items"
    end
  end

  def limits(_), do: nil

  @doc """
  Plot points `[[index, value], ...]` for a numeric array, thinned to about
  `max_points` by keeping the lowest and highest value of each chunk (in
  index order), so both peaks and dips survive. Returns `{points, min, max}`.
  """
  def spectrum(values, max_points \\ 300) when is_list(values) do
    indexed = for {v, i} <- Enum.with_index(values), is_number(v), do: {i, v}

    case indexed do
      [] ->
        {[], nil, nil}

      _ ->
        {lo, hi} = indexed |> Enum.map(&elem(&1, 1)) |> Enum.min_max()

        points =
          indexed
          |> Thinning.minmax(max(div(max_points, 2), 1))
          |> Enum.map(fn {i, v} -> [i, v] end)

        {points, lo, hi}
    end
  end
end
