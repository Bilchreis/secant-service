defmodule SecantServiceWeb.TestSystems.PowerSupplyPages do
  @moduledoc """
  Test system definition: a `PowerSupply` whose view has pages. The page of
  the current keeps a count in a component; that of the voltage names a role
  that is optional, that of the power one that is expected.
  """
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  alias SecantServiceWeb.TestSystems.PowerSupplyPages.Counter

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"current" => ["value", "target", "status"]},
      expected: %{"power" => ["value"]},
      optional: %{"voltage" => ["value"]},
      pages: [
        %{key: "overview", title: "Overview", roles: ["power"], body: &overview/1},
        %{key: "current", title: "Current", roles: ["current"], body: &current/1},
        %{key: "voltage", title: "Voltage", roles: ["voltage"], body: &voltage/1},
        %{key: "power", title: "Power", roles: ["power"], body: &power/1}
      ]
    }
  end

  def overview(assigns) do
    ~H"""
    <div id="sv-body"><.sv_value sys={@sys} role="current" param="value" /></div>
    """
  end

  def current(assigns) do
    ~H"""
    <div id="page-current">
      <.sv_status sys={@sys} role="current" />
      <.sv_input sys={@sys} role="current" param="target" />
      <.live_component module={Counter} id="page-counter" />
    </div>
    """
  end

  def voltage(assigns) do
    ~H"""
    <div id="page-voltage"><.sv_value sys={@sys} role="voltage" param="value" /></div>
    """
  end

  def power(assigns) do
    ~H"""
    <div :if={present?(@sys, "power")} id="page-power">power</div>
    """
  end
end
