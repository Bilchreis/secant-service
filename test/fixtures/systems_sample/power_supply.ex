defmodule SampleSystems.PowerSupply do
  @moduledoc """
  Sample system definition for `bin/check_systems`: the image build checks
  this directory in the built image (SECANT_SYSTEMS_DIR), so a release that
  can no longer compile definitions from source fails there.
  """
  @behaviour SecantServiceWeb.SystemDefinition

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{"current" => SampleSystems.PowerSupply.Current}
end
