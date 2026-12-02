defmodule SecantServiceWeb.TestSystems.BadView do
  @moduledoc "Test system definition `PowerSupply` whose `view/1` returns a plain map."
  @behaviour SecantServiceWeb.SystemDefinition

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{}
  def view(0), do: %{required: %{"current" => ["value"]}}
end
