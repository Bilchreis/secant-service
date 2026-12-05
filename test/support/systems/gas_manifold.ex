defmodule SecantServiceWeb.TestSystems.GasManifold do
  @moduledoc """
  Test system definition: a gas manifold with a view and no role
  definitions. Its module `manifold` has a struct `valves` of bools whose
  members are all optional, a `value` struct of `pressure` and a nested,
  non-optional `valves`, and an optional `setpoint`.
  """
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
