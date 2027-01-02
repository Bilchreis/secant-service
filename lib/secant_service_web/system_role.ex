defmodule SecantServiceWeb.SystemRole do
  @moduledoc """
  One role of a system definition (`SecantServiceWeb.SystemDefinition`): what
  a module bound in that role must have, and the custom card and module plot
  it gets. Every callback is required; a nil card or plot leaves the generic one.

  ## Card

  `card/0` returns `%{body: fun, shown_parameters: names}`:

    * `body` is a function component with the assigns `module`, `node`,
      `node_id_str`, `binding`, `node_state`, `status` and `location`. The
      dashboard renders it inside the usual card (name, class, selection,
      status tint, parameters button).
    * `shown_parameters` lists every parameter the body displays. One that is
      shown but not listed keeps its first value.

  Build DOM ids from `location`, e.g. through
  `SecantServiceWeb.Systems.Components`, and show each parameter at most once:
  two displays of one parameter at one location share an id.

  ## Plot

  The plot of `plot/0` replaces the generic one of a matched module that has a
  `value`.
  """

  @type card :: %{
          body: (map() -> Phoenix.LiveView.Rendered.t()),
          shown_parameters: [String.t()]
        }

  @doc "Parameters a module must have to match this role."
  @callback required_parameters() :: [String.t()]

  @doc "The custom card, or nil for the generic one."
  @callback card() :: card() | nil

  @doc "The custom module plot, or nil for the generic one."
  @callback plot() ::
              SecantService.PlotDB.LinesPlot.t() | SecantService.PlotDB.ArrayPlot.t() | nil
end
