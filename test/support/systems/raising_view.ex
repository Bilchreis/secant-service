defmodule SecantServiceWeb.TestSystems.RaisingView do
  @moduledoc "Test system definition whose view raises, for matching that never fails."
  @behaviour SecantServiceWeb.SystemDefinition

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{}
  def view(0), do: raise("broken view")
end
