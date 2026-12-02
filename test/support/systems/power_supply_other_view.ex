defmodule SecantServiceWeb.TestSystems.PowerSupplyOtherView do
  @moduledoc "Test system definition: `PowerSupply` with a different view body, for reloads."
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{required: %{"current" => ["value"]}, body: &body/1}
  end

  def body(assigns) do
    ~H"""
    <div id="sv-other-body">other body</div>
    """
  end
end
