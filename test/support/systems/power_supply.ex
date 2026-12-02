defmodule SecantServiceWeb.TestSystems.PowerSupply do
  @moduledoc """
  Test system definition: the proposed `PowerSupply` schema, version 0, with
  role cards and a view of the whole system.
  """
  @behaviour SecantServiceWeb.SystemDefinition

  alias SecantServiceWeb.TestSystems.PowerSupply

  def system, do: "PowerSupply"
  def versions, do: [0]

  def roles(0),
    do: %{"current" => PowerSupply.Current, "voltage" => PowerSupply.Voltage}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"current" => ["value", "target", "status"]},
      optional: %{"voltage" => ["value"], "power" => ["value"]},
      commands: %{"current" => ["stop"]},
      body: &PowerSupply.View.body/1
    }
  end
end
