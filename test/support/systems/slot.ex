defmodule SecantServiceWeb.TestSystems.Slot do
  @moduledoc """
  Test system definition: a slot whose view requires the role `queue`,
  expects a role of a subsystem and has an optional one. `sensor` is named
  as expected and as optional, and `queue` at every level.
  """
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  def system, do: "Slot"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"queue" => ["value"]},
      expected: %{
        "temperature.sensor" => ["value"],
        "sensor" => ["value"],
        "queue" => ["status"]
      },
      optional: %{"pressure" => ["value"], "sensor" => ["target"], "queue" => ["target"]},
      commands: %{"queue" => ["stop"]},
      body: &body/1
    }
  end

  def body(assigns) do
    ~H"""
    <div id="sv-slot">{@sys.system.local_name}</div>
    """
  end
end
