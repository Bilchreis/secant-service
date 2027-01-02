defmodule SecantService.StatusCode do
  @moduledoc """
  The SECoP status codes: the range a code is in, and what it means for the
  acquisition of a controller.
  """

  @busy 300..399
  @preparing 340..349
  # `hold` leaves a controller in one of these
  @prepared [150..159, 250..259, 450..459]

  @ranges [
    {:disabled, "DISABLED", 0..99},
    {:idle, "IDLE", 100..199},
    {:warning, "WARN", 200..299},
    {:busy, "BUSY", @busy},
    {:error, "ERROR", 400..499}
  ]

  # the first that fits is the class
  @activity_classes [{"prep", [@preparing]}, {"busy", [@busy]}, {"held", @prepared}]

  @type range :: :disabled | :idle | :warning | :busy | :error | :unknown

  @doc "The range of a code, `:unknown` outside all of them."
  @spec range(term) :: range
  def range(code),
    do: Enum.find_value(@ranges, :unknown, fn {r, _, codes} -> code in codes && r end)

  @doc ~S'The SECoP name of the range of a code, like `"BUSY"`; nil outside all of them.'
  @spec range_name(term) :: String.t() | nil
  def range_name(code),
    do: Enum.find_value(@ranges, fn {_, name, codes} -> code in codes && name end)

  def busy?(code), do: code in @busy
  def preparing?(code), do: code in @preparing
  def prepared?(code), do: Enum.any?(@prepared, &(code in &1))

  @doc ~S"""
  The class of a code in the activity of a controller: `"busy"`, `"prep"`,
  `"held"` or `"other"`; nil for what is not an integer.
  """
  def activity_class(code) when is_integer(code) do
    Enum.find_value(@activity_classes, "other", fn {class, ranges} ->
      Enum.any?(ranges, &(code in &1)) && class
    end)
  end

  def activity_class(_code), do: nil

  @doc "`activity_class/1` as SQL, for the integer expression `code`, which must not be NULL."
  def activity_class_sql(code) do
    whens =
      Enum.map_join(@activity_classes, " ", fn {class, ranges} ->
        "WHEN #{Enum.map_join(ranges, " OR ", &"#{code} BETWEEN #{&1.first} AND #{&1.last}")} THEN '#{class}'"
      end)

    "CASE #{whens} ELSE 'other' END"
  end
end
