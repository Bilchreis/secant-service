defmodule SecantService.PlotDB.Trace do
  @moduledoc """
  One line of a custom lines plot (`SecantService.PlotDB.LinesPlot`): a number
  in the readings of one of the module's parameters, `param`.

    * `path` runs through struct members (`["composition"]`).
    * `pick` chooses an element when the path ends at a numeric array of at
      most 100 elements: `{:index, k}`, `:each` (one trace per element), or
      `{:match, %LabelSource{}, x}` (the element whose label value equals `x`,
      e.g. the mass 28).
    * `label` is fixed text or a `SecantService.PlotDB.LabelSource`.
    * `setpoint?` holds each reading until the next one: a setpoint is only
      recorded when it changes.
    * `hidden?` starts the trace hidden in the legend.
    * `axis` is the y-axis, 0 (left) or 1 (right), on a plot without panels.
    * `panel` is the index of its panel, on a plot with `panels`.
    * `stack` names a stack: the traces of one panel and axis with the same
      `stack` are drawn as filled areas on top of each other, in trace order,
      on an axis that includes 0 unless the panel sets a `min`. They must read
      the same parameter, since ECharts stacks points by position, not by time;
      a stack over several is drawn as plain lines. A setpoint is never stacked.
  """

  alias SecantService.PlotDB.LabelSource
  alias SecantService.ValuePath

  @enforce_keys [:param]
  defstruct param: nil,
            path: [],
            pick: nil,
            label: nil,
            setpoint?: false,
            hidden?: false,
            axis: 0,
            panel: 0,
            stack: nil

  @type pick ::
          nil | {:index, non_neg_integer()} | :each | {:match, LabelSource.t(), number()}

  @type t :: %__MODULE__{
          param: String.t(),
          path: [String.t()],
          pick: pick(),
          label: nil | String.t() | LabelSource.t(),
          setpoint?: boolean(),
          hidden?: boolean(),
          axis: 0 | 1,
          panel: non_neg_integer(),
          stack: String.t() | nil
        }

  @doc """
  The number at `path` in a reading `value`, or at `index` of the array there.
  nil for anything that is not a number. Never raises, and takes members with
  atom keys (live) as well as string keys (stored).
  """
  def extract(value, path, index \\ nil)

  def extract(value, [], nil), do: number(value)

  def extract(value, [], index) when is_list(value) and is_integer(index) and index >= 0,
    do: value |> Enum.at(index) |> number()

  def extract(_value, [], _index), do: nil

  def extract(value, [key | rest], index) when is_map(value) do
    case ValuePath.fetch_member(value, key) do
      {:ok, inner} -> extract(inner, rest, index)
      :error -> nil
    end
  end

  def extract(_value, _path, _index), do: nil

  @doc """
  The value at `path` in a reading, whatever its type, or nil. Never raises.
  """
  def at_path(value, []), do: value

  def at_path(value, [key | rest]) when is_map(value) do
    case ValuePath.fetch_member(value, key) do
      {:ok, inner} -> at_path(inner, rest)
      :error -> nil
    end
  end

  def at_path(_value, _path), do: nil

  defp number(x) when is_number(x), do: x
  defp number(_), do: nil
end
