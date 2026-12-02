defmodule SampleSystems.GasManifold do
  @moduledoc """
  Sample system definition: a gas manifold drawn as a valve diagram. Its
  module `manifold` has a struct parameter `valves` of bools, one member per
  valve; clicking a valve toggles its member.
  """
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def system, do: "GasManifold"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"manifold" => ["valves"]},
      optional: %{"manifold" => ["value"]},
      body: &body/1
    }
  end

  def body(assigns) do
    ~H"""
    <svg viewBox="0 0 240 60" class="w-full max-w-xl">
      <line x1="10" y1="30" x2="230" y2="30" stroke="currentColor" stroke-width="4" />
      <.sv_svg_state
        :for={{valve, x} <- [{"v1", 60}, {"v2", 120}, {"v3", 180}]}
        sys={@sys}
        role="manifold"
        param="valves"
        path={valve}
      >
        <rect x={x - 10} y="20" width="20" height="20" rx="4" class="sv-shape" />
        <text x={x} y="56" text-anchor="middle" font-size="9" fill="currentColor">{valve}</text>
      </.sv_svg_state>
      <.sv_svg_text sys={@sys} role="manifold" param="value" x="230" y="14" text-anchor="end" />
    </svg>
    """
  end
end
