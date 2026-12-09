defmodule SecantServiceWeb.SystemViewWidgetsTestPanel do
  @moduledoc false
  use Phoenix.Component

  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Widgets

  def page(assigns) do
    ~H"""
    <section><.body_of body={@body} sys={@sys} /></section>
    """
  end

  def body_of(assigns) do
    ~H"""
    {@body.(SystemView.body_assigns(assigns))}
    """
  end

  def body(assigns) do
    ~H"""
    <.panel :for={n <- 1..10} sys={@sys} at={"line_#{n}"} />
    """
  end

  attr :sys, :map, required: true
  attr :at, :string, required: true

  def panel(assigns) do
    ~H"""
    <div class="row">
      <span>{@at}</span>
      <Widgets.sv_value
        sys={@sys}
        at={@at}
        role="manifold"
        param="value"
        path="pressure"
        digits={2}
        width={10}
      />
      <Widgets.sv_status sys={@sys} at={@at} role="manifold" width={20} />
      <Widgets.sv_toggle sys={@sys} at={@at} role="manifold" param="valve" />
      <Widgets.sv_input sys={@sys} at={@at} role="manifold" param="mode" />
    </div>
    """
  end
end
