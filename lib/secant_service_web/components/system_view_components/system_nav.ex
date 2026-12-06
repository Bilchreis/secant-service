defmodule SecantServiceWeb.SystemViewComponents.SystemNav do
  @moduledoc """
  Navigation of the live system view (`SecantServiceWeb.SystemNav` builds its
  entries): tabs for the top-level systems of every node, styled like the
  dashboard's node tabs, and a menu for the subsystems of the system on
  screen. Both link to live views with `navigate`.
  """
  use Phoenix.Component

  use SecantServiceWeb, :verified_routes

  import SecantServiceWeb.CoreComponents

  alias SecantService.Util

  attr :entries, :list, required: true, doc: "`SystemNav.node_entries/4` of every node, sorted"
  attr :current, :string, default: nil, doc: "key of the entry on screen"

  def system_tabs(assigns) do
    ~H"""
    <nav :if={@entries != []} id="system-tabs" class="flex flex-wrap gap-2" aria-label="Systems">
      <.link
        :for={entry <- @entries}
        id={"system-tab-" <> dom_id(entry.key)}
        navigate={~p"/systems/#{entry.address}/#{entry.target}"}
        aria-current={if(entry.key == @current, do: "page")}
        title={if(entry.connected?, do: "Node connected", else: "Node disconnected")}
        data-connected={to_string(entry.connected?)}
        class={[
          "flex min-h-11 min-w-0 items-center gap-2.5 rounded-lg border py-1.5 pr-4 pl-3 text-left transition-colors",
          if(entry.key == @current,
            do: "border-primary bg-base-100",
            else: "border-line hover:bg-base-100"
          )
        ]}
      >
        <span class={[
          "size-2.5 shrink-0 rounded-full",
          if(entry.connected?, do: "bg-st-idle-fill", else: "bg-st-off")
        ]}></span>
        <span class="flex min-w-0 flex-col leading-tight">
          <span class="truncate font-mono font-semibold">{entry.local_name}</span>
          <span class="truncate font-mono text-[11px] text-muted">
            {Util.display_name(entry.equipment_id)} · {entry.address}
          </span>
        </span>
      </.link>
    </nav>
    """
  end

  attr :entry, :map, default: nil, doc: "the entry of the system on screen"
  attr :local_name, :string, required: true, doc: "the system on screen"

  @doc "The subsystem menu: shown when the entry has at least two members with a view."
  def subsystem_menu(assigns) do
    ~H"""
    <div :if={menu?(@entry)} id="subsystem-menu" class="dropdown">
      <div
        tabindex="0"
        role="button"
        aria-haspopup="menu"
        aria-label={"Switch subsystem of " <> @entry.local_name}
        class="btn btn-xs border-line bg-transparent font-mono font-normal"
      >
        <.icon name="hero-squares-2x2-micro" class="size-3.5 text-muted" />
        {@local_name}
        <.icon name="hero-chevron-down-micro" class="size-3.5 text-muted" />
      </div>
      <ul
        tabindex="-1"
        role="menu"
        class="menu dropdown-content menu-sm z-40 mt-2 max-h-[60vh] w-64 flex-nowrap overflow-y-auto rounded-box border border-line bg-base-100 p-2 shadow-xl"
      >
        <li :for={member <- @entry.members} role="none">
          <%= if member.view? do %>
            <.link
              id={"subsystem-" <> dom_id(member.key)}
              role="menuitem"
              navigate={~p"/systems/#{@entry.address}/#{member.local_name}"}
              aria-current={if(member.local_name == @local_name, do: "page")}
              class={["font-mono", member.local_name == @local_name && "menu-active"]}
              style={indent(member.depth)}
            >
              {member.local_name}
            </.link>
          <% else %>
            <span
              id={"subsystem-" <> dom_id(member.key)}
              data-label
              class="menu-disabled font-mono text-muted"
              style={indent(member.depth)}
            >
              {member.local_name}
            </span>
          <% end %>
        </li>
      </ul>
    </div>
    """
  end

  defp menu?(nil), do: false
  defp menu?(entry), do: Enum.count(entry.members, & &1.view?) > 1

  defp indent(depth), do: "padding-left: #{0.75 + depth}rem"

  @doc "A DOM id part for a system key."
  def dom_id(key), do: Base.encode16(key, case: :lower)
end
