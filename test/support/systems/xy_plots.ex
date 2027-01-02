defmodule SecantServiceWeb.TestSystems.XYPlots do
  @moduledoc "Test system definition for x–y plots."
  @behaviour SecantServiceWeb.SystemDefinition

  alias SecantServiceWeb.TestSystems.XYPlots.View

  def system, do: "XYPlots"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"x" => ["value"], "y" => ["value"]},
      # plots fetch their own readings, so roles need no parameter list
      optional: %{"series" => [], "segment" => [], "loop" => [], "setpoint" => []},
      body: &View.body/1
    }
  end
end
