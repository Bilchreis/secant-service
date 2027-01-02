defmodule SecantServiceWeb.TestSystems.GasManifold do
  @moduledoc "Test system definition for `GasManifold` (view only, no role definitions)."
  @behaviour SecantServiceWeb.SystemDefinition

  alias SecantServiceWeb.TestSystems.GasManifold.View

  def system, do: "GasManifold"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"manifold" => ["valves", "value"]},
      optional: %{"manifold" => ["setpoint", "status"]},
      body: &View.body/1
    }
  end
end
