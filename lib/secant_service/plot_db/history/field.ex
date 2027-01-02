defmodule SecantService.PlotDB.History.Field do
  @moduledoc """
  One number or state inside a parameter, thinned by itself. What the plots draw of a
  parameter's readings is a list of fields, for which
  `SecantService.PlotDB.History` keeps the readings that matter:

    * `double`, `int`, `scaled`: one `:number` field
    * `enum`: one `:state` field
    * numeric `array`: one `:number_array` field
    * `struct`: the fields of its members, nested structs included

  How a field picks its readings is its *picker*, chosen by the SECoP type
  of its values (for an array, of its elements) and can be set in the config:

      config :secant_service, SecantService.PlotDB.History,
        pickers: %{"double" => :extremes, "enum" => :each_state}

    * `:extremes`: those with the lowest and highest value
    * `:each_state`: the first of each value (an enum parameter of its own keeps
      more, see `SecantService.PlotDB.History`)
    * `:first_last`: no others

  The extremes of an array are those of each element, or of the whole array when
  it is wider than `wide_array/0`.
  """

  import SecantService.Util, only: [is_number_type: 1]

  alias SecantService.SecNodes.Reading.Storage

  @default_pickers %{
    "double" => :extremes,
    "scaled" => :extremes,
    "int" => :extremes,
    "enum" => :each_state
  }

  @pickers [:extremes, :each_state, :first_last]

  @wide_array 16
  # assumed for an array whose datainfo has no length
  @default_array_len 16
  @max_declared_len 1_000
  # assumed for a type without members that is picked by :each_state
  @default_states 8

  @type picker :: :extremes | :each_state | :first_last

  @type t :: %__MODULE__{
          kind: :number | :state | :number_array,
          type: String.t(),
          source: {:column, atom} | {:json, [String.t()]},
          picker: picker,
          elements: pos_integer,
          per_element?: boolean,
          states: pos_integer
        }

  defstruct [:kind, :type, :source, :picker, elements: 1, per_element?: false, states: 1]

  @doc "The fields of a datainfo; empty when nothing of it is plotted."
  @spec from_datainfo(map | nil) :: [t]
  def from_datainfo(%{"type" => "struct"} = datainfo), do: struct_fields(datainfo, ["value"])

  def from_datainfo(%{"type" => _} = datainfo),
    do: fields(datainfo, {:column, Storage.column(datainfo)})

  def from_datainfo(_datainfo), do: []

  @doc """
  The length an array's datainfo declares (`maxlen`, else `minlen`), or nil. It
  comes from the node, so only a positive integer counts, and with `max:` none
  above that: where the length decides how many rows or lines are drawn, a bogus
  huge one must not make the browser build that many.
  """
  def declared_length(datainfo, opts \\ []) do
    max = Keyword.get(opts, :max)

    Enum.find(
      [datainfo["maxlen"], datainfo["minlen"]],
      &(is_integer(&1) and &1 > 0 and (max == nil or &1 <= max))
    )
  end

  @doc "Longest declared array length a plot draws rows or lines for."
  def max_drawn_length, do: @max_declared_len

  @doc "Arrays wider than this are picked as a whole, not per element."
  def wide_array, do: @wide_array

  @doc "How many values a reading adds to the chart."
  def points_per_reading(fields),
    do: fields |> Enum.map(& &1.elements) |> Enum.sum() |> max(1)

  @doc """
  About how many readings a bucket keeps, for the value budget. An enum parameter
  can keep two per state.
  """
  def picks_per_bucket(fields), do: 2 + (fields |> Enum.map(&picks/1) |> Enum.sum())

  defp picks(%__MODULE__{picker: :first_last}), do: 0
  defp picks(%__MODULE__{picker: :extremes} = c), do: 2 * groups(c)
  defp picks(%__MODULE__{picker: :each_state} = c), do: c.states * groups(c)

  defp groups(%__MODULE__{per_element?: true, elements: n}), do: n
  defp groups(_field), do: 1

  defp fields(%{"type" => type} = datainfo, source) when is_number_type(type) do
    [field(:number, type, source, datainfo)]
  end

  defp fields(%{"type" => "enum"} = datainfo, source) do
    [field(:state, "enum", source, datainfo)]
  end

  defp fields(%{"type" => "array", "members" => %{"type" => member}} = datainfo, source)
       when is_number_type(member) do
    elements = declared_length(datainfo) || @default_array_len

    [
      %{
        field(:number_array, member, source, datainfo["members"])
        | elements: elements,
          per_element?: elements <= @wide_array
      }
    ]
  end

  defp fields(%{"type" => "struct"} = datainfo, {:json, path}),
    do: struct_fields(datainfo, path)

  defp fields(_datainfo, _source), do: []

  defp struct_fields(%{"members" => members}, path) when is_map(members) do
    members
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {name, sub} -> fields(sub, {:json, path ++ [name]}) end)
  end

  defp struct_fields(_datainfo, _path), do: []

  defp field(kind, type, source, datainfo) do
    picker = picker(type)

    %__MODULE__{
      kind: kind,
      type: type,
      source: source,
      picker: picker,
      states: states(picker, datainfo)
    }
  end

  defp states(:each_state, %{"members" => members}) when is_map(members),
    do: max(map_size(members), 1)

  defp states(:each_state, _datainfo), do: @default_states
  defp states(_picker, _datainfo), do: 1

  @doc "The picker for values of a SECoP type, from the config or the defaults."
  def picker(type) do
    configured =
      :secant_service
      |> Application.get_env(SecantService.PlotDB.History, [])
      |> Keyword.get(:pickers, %{})

    case Map.get(configured, type) || Map.get(@default_pickers, type, :extremes) do
      picker when picker in @pickers ->
        picker

      other ->
        raise ArgumentError,
              "unknown history picker #{inspect(other)} for #{type}, expected one of #{inspect(@pickers)}"
    end
  end
end
