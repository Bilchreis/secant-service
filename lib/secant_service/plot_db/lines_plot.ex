defmodule SecantService.PlotDB.LinesPlot do
  @moduledoc """
  A custom module plot of number traces (`SecantService.PlotDB.Trace`).

  On one panel (no `panels`, every trace in panel 0) it has up to two
  y-axes: `axes` names them, and an axis without a name or unit takes the
  unit of its first trace.

  With `panels` it is drawn as panels stacked vertically, one y-axis each,
  sharing the time axis (zoomed and moved together); each trace goes on
  the panel its `panel` index names, and `axes` and a trace's `axis` are
  ignored. A panel names its axis like `axes` (`name`, `unit`) and may fix
  its range (`min`, `max`, e.g. 0 to 100 for percentages stacked as areas).
  A panel without a trace to draw is left out, and a trace whose `panel`
  is not one of `panels` is not drawn. Every panel's time axis spans the
  readings of all of them.

      %LinesPlot{
        panels: [%{name: "composition", unit: "%", min: 0, max: 100}, %{name: "total flow"}],
        traces: [
          %Trace{param: "value", path: ["composition"], pick: :each,
                 label: %LabelSource{path: ["gas_list"]}, stack: "gases"},
          %Trace{param: "value", path: ["total_flow"], label: "total flow", panel: 1},
          %Trace{param: "target", path: ["total_flow"], label: "target",
                 setpoint?: true, panel: 1}
        ]
      }
  """

  alias SecantService.PlotDB.Trace

  defstruct axes: [], panels: [], traces: []

  @type axis :: %{optional(:name) => String.t() | nil, optional(:unit) => String.t() | nil}

  @type panel :: %{
          optional(:name) => String.t() | nil,
          optional(:unit) => String.t() | nil,
          optional(:min) => number() | nil,
          optional(:max) => number() | nil
        }

  @type t :: %__MODULE__{axes: [axis()], panels: [panel()], traces: [Trace.t()]}
end
