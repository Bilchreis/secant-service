defmodule SampleSystems.PowerSupply.View do
  @moduledoc "Sample system view: the README's power supply example."
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Layout
  import SecantServiceWeb.SystemView.Widgets

  def body(assigns) do
    ~H"""
    <.sv_grid>
      <.sv_panel title="Current">
        <:actions>
          <.sv_status sys={@sys} role="current" />
          <.sv_command sys={@sys} role="current" command="stop" />
        </:actions>
        <span class="text-2xl"><.sv_value sys={@sys} role="current" param="value" /></span>
        <.sv_input sys={@sys} role="current" param="target" label="Set current" />
        <span>Voltage: <.sv_value sys={@sys} role="voltage" param="value" /></span>
      </.sv_panel>
      <.sv_panel title="Last readings">
        <.sv_plot sys={@sys} role="current" />
      </.sv_panel>
    </.sv_grid>
    """
  end
end
