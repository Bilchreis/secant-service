defmodule SecantServiceWeb.RecordingsComponents do
  @moduledoc "What the two lists of the Recordings page share."
  use SecantServiceWeb, :html

  attr :by, :atom, required: true, values: [:nodes, :systems]

  @doc "The heading of the page, and the switch between its lists."
  def recordings_header(assigns) do
    ~H"""
    <div class="flex flex-wrap items-end justify-between gap-x-6 gap-y-3">
      <div>
        <h1 class="sc-title">Recordings</h1>
        <p class="mt-1.5 text-muted">
          Everything the equipment reported, kept from connection to connection.
        </p>
      </div>
      <nav id="recordings-switch" aria-label="List recordings by" class="sc-seg bg-base-300!">
        <.switch_link id="recordings-by-node" to={~p"/browse"} current={@by == :nodes}>
          <.icon name="hero-server-micro" class="size-4" /> Nodes
        </.switch_link>
        <.switch_link id="recordings-by-system" to={~p"/browse/systems"} current={@by == :systems}>
          <.system_icon /> Systems
        </.switch_link>
      </nav>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :current, :boolean, required: true
  slot :inner_block, required: true

  defp switch_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      aria-current={@current && "page"}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end
end
