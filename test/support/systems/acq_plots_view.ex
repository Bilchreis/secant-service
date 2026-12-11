defmodule SecantServiceWeb.TestSystems.AcqPlots.View do
  @moduledoc false
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def body(assigns) do
    ~H"""
    <div id="sv-acq-body" class="grid gap-3">
      <.sv_plot sys={@sys} role="u" />
      <.sv_xy_plot sys={@sys} x="u" y="i" series="series" segment="segment" />
      <.sv_xy_plot sys={@sys} x="u" y="other" />
    </div>
    """
  end
end
