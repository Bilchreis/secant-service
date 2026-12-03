defmodule SecantServiceWeb.TestSystems.GasManifold.View do
  @moduledoc "Test view body of the `GasManifold` test system: the valves as an SVG diagram, a toggle, an input and a form."
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def body(assigns) do
    ~H"""
    <div id="sv-body" class="grid gap-3">
      <svg viewBox="0 0 200 40" class="w-full">
        <rect x="0" y="15" width="200" height="10" class="fill-base-300" />
        <.sv_svg_state
          :for={{v, x} <- [{"v1", 40}, {"v2", 100}, {"v3", 160}]}
          sys={@sys}
          role="manifold"
          param="valves"
          path={v}
        >
          <circle
            cx={x}
            cy="20"
            r="8"
            class="sv-shape"
          />
        </.sv_svg_state>
      </svg>
      <div id="sv-pressure">
        <.sv_value sys={@sys} role="manifold" param="value" path="pressure" />
      </div>
      <.sv_toggle sys={@sys} role="manifold" param="value" path="valves.v3" label="v3 (whole value)" />
      <.sv_input sys={@sys} role="manifold" param="setpoint" />
      <.sv_form sys={@sys} role="manifold" param="value" label="Set all">
        <.sv_field sys={@sys} role="manifold" param="value" path="pressure" />
        <.sv_field sys={@sys} role="manifold" param="value" path="valves.v1" />
      </.sv_form>
    </div>
    """
  end
end
