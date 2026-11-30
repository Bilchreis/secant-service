defmodule SampleSystems.PowerSupply.Current do
  @moduledoc "Sample role: a card with the current and its mode, and a two-axis plot."
  @behaviour SecantServiceWeb.SystemRole
  use Phoenix.Component

  import SecantServiceWeb.Systems.Components

  alias SecantService.PlotDB.LinesPlot
  alias SecantService.PlotDB.Trace

  def required_parameters, do: ["control_active"]

  def card, do: %{body: &body/1, shown_parameters: ["value", "control_active"]}

  def plot do
    %LinesPlot{
      traces: [
        %Trace{param: "value"},
        %Trace{param: "target", setpoint?: true},
        %Trace{param: "voltage_limit", axis: 1}
      ]
    }
  end

  def body(assigns) do
    ~H"""
    <div class="flex flex-col gap-1.5">
      <.card_param node={@node} module={@module} location={@location} name="value" variant={:hero} />
      <.card_param node={@node} module={@module} location={@location} name="control_active" />
    </div>
    """
  end
end
