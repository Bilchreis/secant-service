defmodule SecantService.PlotDB.ArrayPlot do
  @moduledoc """
  A custom module plot: the generic array plot of the module's `value` (a
  time × index heatmap, or the latest reading of a long array) with its index
  labelled from another parameter.

    * `labels` is a `SecantService.PlotDB.LabelSource` that names a parameter,
      e.g. `_mass` for a mass spectrum's indexes as `m/z 28`. The labels show
      when the source has no more entries than the plot has room for: 100 in a
      heatmap, 4000 in a latest reading.
    * `axis_name` names the index axis.
  """

  alias SecantService.PlotDB.LabelSource

  defstruct labels: nil, axis_name: nil

  @type t :: %__MODULE__{labels: LabelSource.t() | nil, axis_name: String.t() | nil}
end
