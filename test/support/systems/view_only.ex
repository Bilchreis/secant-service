defmodule SecantServiceWeb.TestSystems.ViewOnly do
  @moduledoc "Test system definition `Panel`: a view and no role definitions."
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  def system, do: "Panel"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0),
    do: %SecantServiceWeb.SystemView{required: %{"main" => ["value"]}, body: &body/1}

  def body(assigns) do
    ~H"""
    <div id="sv-panel">{@sys.system.local_name}</div>
    """
  end
end
