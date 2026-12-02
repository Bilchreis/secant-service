defmodule SecantServiceWeb.TestSystems.GasAnalysis do
  @moduledoc """
  Test system definition `GasAnalysis`: a synoptic view of three devices
  that are each optional, drawing a device's part only when it is there.
  """
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  @devices ~w(ms.spectrum gc.concentration ftir.concentration)

  def system, do: "GasAnalysis"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      optional: Map.new(@devices, &{&1, ["status"]}),
      body: &body/1
    }
  end

  def body(assigns) do
    assigns = assign(assigns, :devices, @devices)

    ~H"""
    <div id="sv-analysis">
      <p :if={not Enum.any?(@devices, &present?(@sys, &1))} id="sv-no-device">No device</p>
      <div
        :for={role <- @devices}
        :if={present?(@sys, role)}
        id={"sv-part-" <> hd(String.split(role, "."))}
      >
        <.sv_status sys={@sys} role={role} />
      </div>
    </div>
    """
  end
end
