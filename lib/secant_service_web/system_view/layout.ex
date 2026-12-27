defmodule SecantServiceWeb.SystemView.Layout do
  @moduledoc """
  The layout of the bodies of system views (`SecantServiceWeb.SystemView`):
  panels, the grid they are in, and content that scrolls by itself.

  The service fits a page to the window and fills it (see *Fitting the window*
  in the system views guide). It can do that with what these components lay
  out, so a definition needs no class or style of its own for it:

      <.sv_grid>
        <.sv_panel title="Heating">
          <:actions><.sv_status sys={@sys} role="heating" /></:actions>
          <.sv_plot sys={@sys} role="heating" height={200} />
        </.sv_panel>
        <.sv_panel title="Concentrations">
          <.sv_scroll label="Concentrations">…</.sv_scroll>
        </.sv_panel>
      </.sv_grid>

  They know nothing of roles and values; those are for
  `SecantServiceWeb.SystemView.Widgets`.
  """
  use Phoenix.Component

  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :actions, doc: "beside the title, e.g. a status and a stop button"
  slot :inner_block, required: true

  @doc """
  A titled panel. Those of a row of `sv_grid/1` are equally high, and one with
  less in it is empty at the bottom.
  """
  def sv_panel(assigns) do
    ~H"""
    <section class={["sv-panel p-3 min-w-0", @class]} {@rest}>
      <%!-- one line however narrow, so that the panels of a row start alike: what
           the title leaves is for the actions, whose status is cut off first --%>
      <div class="sv-panel-head">
        <div class="sv-panel-title">
          <h3 class="truncate text-[15px] leading-6 font-bold" title={@title}>{@title}</h3>
          <p :if={@subtitle} class="truncate text-xs text-muted" title={@subtitle}>{@subtitle}</p>
        </div>
        <div :if={@actions != []} class="sv-panel-actions">
          {render_slot(@actions)}
        </div>
      </div>
      <div class="sv-panel-body gap-2">
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  attr :min, :string, default: "26rem", doc: "the least width of a column, a CSS length"
  attr :class, :any, default: nil
  attr :style, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  A grid of panels, in as few columns as the window has the height for. Put all
  panels of a page directly into one grid, so that they share its rows.
  """
  def sv_grid(assigns) do
    ~H"""
    <div class={["sv-grid", @class]} style={"--sv-grid-min: #{@min};#{@style}"} {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  Panels on top of each other in one column of `sv_grid/1`. The last one takes
  the height that others in the row need more.
  """
  def sv_stack(assigns) do
    ~H"""
    <div class={["sv-stack", @class]} {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :height, :string, default: "24rem", doc: "the greatest height, a CSS length"

  attr :label, :string,
    default: nil,
    doc: "names it and makes it reachable by keyboard: for content without a field or button"

  attr :divided, :boolean,
    default: false,
    doc: "a line above and below, for a form whose buttons follow"

  attr :class, :any, default: nil
  attr :style, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  Content that can grow, such as a queue, a table or a form a node describes:
  above `height` it scrolls by itself. Without it, each entry makes the whole
  page smaller. Keep buttons that must stay in sight outside of it.
  """
  def sv_scroll(assigns) do
    ~H"""
    <div
      class={["sv-scroll", @divided && "sv-scroll-divided", @class]}
      style={"--sv-scroll-h: #{@height};#{@style}"}
      role={@label && "region"}
      aria-label={@label}
      tabindex={@label && "0"}
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end
end
