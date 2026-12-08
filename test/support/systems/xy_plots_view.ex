defmodule SecantServiceWeb.TestSystems.XYPlots.View do
  @moduledoc """
  Test view body of the `XYPlots` system: one x–y plot per case. Exact
  pairing with a series and a segment, two members of one struct, as-of
  against a setpoint, a log axis, an absent role and a path to a string.
  """
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def body(assigns) do
    ~H"""
    <div id="sv-body" class="grid gap-3">
      <.sv_xy_plot sys={@sys} x="x" y="y" series="series" segment="segment" />
      <.sv_xy_plot sys={@sys} x={{"loop", "value", "field"}} y={{"loop", "value", "moment"}} />
      <.sv_xy_plot sys={@sys} x={{"setpoint", "target"}} y="y" pair={{:asof, 5_000}} />
      <.sv_xy_plot sys={@sys} x="setpoint" y="y" y_scale="log" window={600} />
      <.sv_xy_plot sys={@sys} x="absent" y="y" />
      <.sv_xy_plot sys={@sys} x="x" y={{"loop", "value", "label"}} />
    </div>
    """
  end
end
