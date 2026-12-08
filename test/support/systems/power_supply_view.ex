defmodule SecantServiceWeb.TestSystems.PowerSupply.View do
  @moduledoc "Test view body of the `PowerSupply` test system, built from the widget kit."
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def body(assigns) do
    ~H"""
    <div id="sv-body" class="grid gap-3">
      <span id="sv-system">{@sys.system.local_name}</span>
      <div id="sv-current">
        <.sv_value sys={@sys} role="current" param="value" />
      </div>
      <.sv_status sys={@sys} role="current" />
      <.sv_input sys={@sys} role="current" param="target" />
      <.sv_command sys={@sys} role="current" command="stop" />
      <div id="sv-voltage"><.sv_value sys={@sys} role="voltage" param="value" /></div>
      <div id="sv-power"><.sv_value sys={@sys} role="power" param="value" /></div>
      <%!-- parts of a synoptic view drawn only when their device is there --%>
      <div :if={present?(@sys, "voltage")} id="sv-voltage-part">voltage</div>
      <div :if={present?(@sys, "power")} id="sv-power-part">power</div>
      <.sv_plot sys={@sys} role="current" />
      <.sv_sparkline sys={@sys} role="current" />
      <%!-- a parameter other than the value, one that is no number, one the module lacks --%>
      <.sv_sparkline sys={@sys} role="current" param="target" />
      <.sv_sparkline sys={@sys} role="current" param="status" />
      <.sv_sparkline sys={@sys} role="current" param="nothing" />
      <%!-- an optional role: no trend where it is absent --%>
      <.sv_sparkline sys={@sys} role="power" />
    </div>
    """
  end
end
