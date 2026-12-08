defmodule SecantServiceWeb.TestSystems.XYPlots do
  @moduledoc """
  Test system definition: a view of x–y plots. Roles `x` and `y` (numbers
  stamped alike), `series` (an enum), `segment` (an int), `loop` (a struct
  of `field`, `moment` and the string `label`) and `setpoint` (a `value`
  and a `target`).
  """
  @behaviour SecantServiceWeb.SystemDefinition

  alias SecantServiceWeb.TestSystems.XYPlots.View

  def system, do: "XYPlots"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"x" => ["value"], "y" => ["value"]},
      # the plots load their own readings: the roles are declared, their
      # parameters need not be
      optional: %{"series" => [], "segment" => [], "loop" => [], "setpoint" => []},
      body: &View.body/1
    }
  end
end
