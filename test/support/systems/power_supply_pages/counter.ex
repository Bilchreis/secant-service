defmodule SecantServiceWeb.TestSystems.PowerSupplyPages.Counter do
  @moduledoc "Test component with state of its own, for a page of a view."
  use Phoenix.LiveComponent

  def mount(socket), do: {:ok, assign(socket, :clicks, 0)}
  def handle_event("count", _params, socket), do: {:noreply, update(socket, :clicks, &(&1 + 1))}

  def render(assigns) do
    ~H"""
    <button id={@id} type="button" phx-click="count" phx-target={@myself}>{@clicks}</button>
    """
  end
end
