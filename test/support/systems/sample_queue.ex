defmodule SecantServiceWeb.TestSystems.SampleQueue do
  @moduledoc """
  Test system definition: a queue whose view has a LiveView component with
  state of its own (`SampleQueue.Mover`), which runs the command `_move`.
  """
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
