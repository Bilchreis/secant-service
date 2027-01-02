defmodule SecantService.PlotDB.LinesPlot do
  @moduledoc """
  A custom module plot of number traces (`SecantService.PlotDB.Trace`), at most
  16 of them.

  Without `panels` it has one panel with up to two y-axes, which `axes` name
  (`name`, `unit`). An axis without a unit takes that of its first trace.

  With `panels` it is drawn as panels above each other, one y-axis each, which
  share the time axis. A trace goes on the panel its `panel` index names; `axes`
  and a trace's `axis` are ignored. A panel names its axis as `axes` do, and may
  fix its range (`min`, `max`). A panel without a trace to draw is left out, and
  so is a trace whose `panel` does not exist.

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
