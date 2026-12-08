defmodule SecantServiceWeb.TestSystems.SampleQueue.View do
  @moduledoc "Test view body of the `SampleQueue` test system: a value and a component with state."
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  alias SecantServiceWeb.TestSystems.SampleQueue.Mover

  def body(assigns) do
    ~H"""
    <div id="sv-queue-body" class="grid gap-3">
      <div id="sv-queue-value"><.sv_value sys={@sys} role="queue" param="value" /></div>
      <.live_component module={Mover} id={dom_id(@sys, ["queue", "mover"])} sys={@sys} />
    </div>
    """
  end
end
