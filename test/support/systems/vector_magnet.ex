defmodule SecantServiceWeb.TestSystems.VectorMagnet do
  @moduledoc "Test system definition: a vector magnet whose view reads into its subsystems."
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  def system, do: "VectorMagnet"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"X.current" => ["value"]},
      optional: %{"main.current" => ["value"]},
      body: &body/1
    }
  end

  def body(assigns) do
    ~H"""
    <div id="sv-body">{@sys.system.local_name}</div>
    """
  end
end
