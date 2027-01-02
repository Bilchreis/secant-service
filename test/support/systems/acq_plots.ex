defmodule SecantServiceWeb.TestSystems.AcqPlots do
  @moduledoc "Test system with both plot widgets on acquisition channels (`u`, `i`) and a separate module (`other`)."
  @behaviour SecantServiceWeb.SystemDefinition

  alias SecantServiceWeb.TestSystems.AcqPlots.View

  def system, do: "AcqPlots"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"u" => ["value"], "i" => ["value"]},
      optional: %{"other" => ["value"], "series" => [], "segment" => []},
      body: &View.body/1
    }
  end
end
