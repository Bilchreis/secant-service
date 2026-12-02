defmodule SampleSystems.PowerSupply.View do
  @moduledoc "Sample system view: the README's power supply example."
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def body(assigns) do
    ~H"""
    <div class="grid gap-4 md:grid-cols-2">
      <div class="flex flex-col gap-2">
        <.sv_status sys={@sys} role="current" />
        <div class="text-2xl"><.sv_value sys={@sys} role="current" param="value" /></div>
        <.sv_input sys={@sys} role="current" param="target" label="Set current" />
        <span>Voltage: <.sv_value sys={@sys} role="voltage" param="value" /></span>
        <.sv_command sys={@sys} role="current" command="stop" />
      </div>
      <.sv_plot sys={@sys} role="current" />
    </div>
    """
  end
end
