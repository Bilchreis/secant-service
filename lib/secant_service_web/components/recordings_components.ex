defmodule SecantServiceWeb.RecordingsComponents do
  @moduledoc "What the two lists of the Recordings page share."
  use SecantServiceWeb, :html

  attr :by, :atom, required: true, values: [:nodes, :systems]

  @doc "The heading of the page, and the switch between its lists."
  def recordings_header(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <h1 class="text-xl font-bold tracking-tight text-base-content">Recordings</h1>
        <nav
          id="recordings-switch"
          aria-label="List recordings by"
          class="sc-well inline-flex items-center gap-0.5 rounded-field border p-0.5"
        >
          <.switch_link id="recordings-by-node" to={~p"/browse"} current={@by == :nodes}>
            <.icon name="hero-server-micro" class="size-3.5" /> Nodes
          </.switch_link>
          <.switch_link id="recordings-by-system" to={~p"/browse/systems"} current={@by == :systems}>
            <.system_icon class="size-3.5" /> Systems
          </.switch_link>
        </nav>
      </div>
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
      class={[
        "inline-flex items-center gap-1.5 rounded-[5px] px-3 py-1 text-xs transition-all",
        if(@current,
          do: "bg-base-100 font-semibold text-base-content shadow-[var(--sc-shadow-card)]",
          else: "font-medium text-muted hover:bg-base-100/60 hover:text-base-content"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end
end
