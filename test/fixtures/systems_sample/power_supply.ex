defmodule SampleSystems.PowerSupply do
  @moduledoc """
  Sample system definition for `bin/check_systems`: the image build fails if the release can no longer compile
  definitions from source (`SECANT_SYSTEMS_DIR`).
  """
  @behaviour SecantServiceWeb.SystemDefinition

  alias SampleSystems.PowerSupply.View

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{"current" => SampleSystems.PowerSupply.Current}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"current" => ["value", "target", "status"]},
      optional: %{"voltage" => ["value"]},
      commands: %{"current" => ["stop"]},
      body: &View.body/1
    }
  end
end
