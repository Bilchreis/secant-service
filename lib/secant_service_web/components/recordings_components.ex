defmodule SecantServiceWeb.RecordingsComponents do
  @moduledoc "What the two lists of the Recordings page share."
  use SecantServiceWeb, :html

  attr :by, :atom, required: true, values: [:nodes, :systems]

  @doc "The heading of the page, and the switch between its lists."
  def recordings_header(assigns) do
    ~H"""
    <div class="sc-page-head flex flex-wrap items-center justify-between gap-3">
      <div>
        <h1>Recordings</h1>
        <p>
          {if @by == :nodes,
            do: "Open a session to plot readings or export data.",
            else: "Select a system to see its recorded runs."}
        </p>
      </div>
      <nav id="recordings-switch" aria-label="List recordings by" class="join">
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
      class={[
        "btn btn-sm join-item border-line",
        if(@current, do: "bg-base-300 font-semibold", else: "bg-transparent font-normal text-muted")
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end
end
