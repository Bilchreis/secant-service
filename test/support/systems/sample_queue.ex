defmodule SecantServiceWeb.TestSystems.SampleQueue do
  @moduledoc "Test system definition with a stateful LiveComponent (`SampleQueue.Mover`)."
  @behaviour SecantServiceWeb.SystemDefinition

  alias SecantServiceWeb.TestSystems.SampleQueue.View

  def system, do: "SampleQueue"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"queue" => ["value"]},
      commands: %{"queue" => ["_move"]},
      body: &View.body/1
    }
  end
end
