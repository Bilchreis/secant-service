defmodule SecantServiceWeb.TestSystems.RaisingBody do
  @moduledoc "Test system definition whose view body raises when it renders."
  @behaviour SecantServiceWeb.SystemDefinition

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"current" => ["value"]},
      body: fn _assigns -> raise "broken body" end
    }
  end
end
