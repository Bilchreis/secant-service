defmodule SecantServiceWeb.SystemViewComponents.SystemNav do
  @moduledoc """
  Navigation of the live system view (`SecantServiceWeb.SystemNav` builds its
  entries and tabs): tabs for the top-level systems of all nodes, one per
  equipment id and system, styled like the dashboard's node list and with the
  same dropdown to choose a node, and a menu for the subsystems of the system
  on screen. All link to live views with `navigate`.
  """
  use Phoenix.Component

  use SecantServiceWeb, :verified_routes

  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.NodeGroupComponents

  alias SecantService.NodeGroups
  alias SecantService.Util

  attr :tabs, :list, required: true, doc: "`SecantServiceWeb.SystemNav.tabs/2`"
  attr :current, :string, default: nil, doc: "key of the entry on screen"
  attr :address, :string, default: nil, doc: "address of the node on screen"

  @doc """
  One tab per equipment id and top-level system. It shows the node on screen
  or else its primary one, and opens the primary one; with several nodes a
  dropdown opens the system on each of them.
  """
  def system_tabs(assigns) do
    ~H"""
    <nav
      :if={@tabs != []}
      id="system-tabs"
      class="relative flex flex-wrap gap-2"
      aria-label="Systems"
    >
      <div
        :for={%{shown: entry, primary: primary} = tab <- @tabs}
        id={"system-group-" <> NodeGroups.dom_id(tab.key)}
        class={[
          "flex max-w-full items-stretch rounded-lg border transition-colors sm:relative",
          length(tab.members) > 1 && "sm:min-w-84",
          if(entry.key == @current,
            do: "border-primary bg-base-100",
            else: "border-line hover:bg-base-100"
          )
        ]}
      >
        <.link
          id={"system-tab-" <> dom_id(entry.key)}
          navigate={~p"/systems/#{primary.address}/#{primary.target}"}
          aria-current={if(entry.key == @current, do: "page")}
          title={tab_title(tab)}
          data-connected={to_string(entry.online?)}
          class="flex min-h-11 min-w-0 flex-1 items-center gap-2.5 rounded-lg py-1.5 pr-4 pl-3 text-left"
        >
          <span class={[
            "size-2.5 shrink-0 rounded-full",
            if(entry.online?, do: "bg-st-idle-fill", else: "bg-st-off")
          ]}></span>
          <span class="flex min-w-0 flex-col leading-tight">
            <span class="truncate font-mono font-semibold">{entry.local_name}</span>
            <span class="truncate font-mono text-[11px] text-muted">
              {Util.display_name(entry.equipment_id)} · {entry.address}
            </span>
          </span>
          <.online_hint group={tab} />
        </.link>
        <.member_dropdown
          :if={length(tab.members) > 1}
          id={"system-dropdown-" <> NodeGroups.dom_id(tab.key)}
          label={"Choose one of the #{length(tab.members)} nodes with #{entry.local_name}"}
          members={tab.members}
          current={@address}
          class="border-l border-line"
        >
          <:item :let={member}>
            <.link
              id={"system-node-" <> dom_id(member.key)}
              navigate={~p"/systems/#{member.address}/#{member.target}"}
              aria-current={if(member.address == @address, do: "true")}
              class={item_class()}
            >
              <.member_label
                id={"system-node-since-" <> dom_id(member.key)}
                member={member}
                current={@address}
              />
            </.link>
          </:item>
        </.member_dropdown>
      </div>
    </nav>
    """
  end

  # names the node the tab opens, when that is not the one it shows
  defp tab_title(%{shown: shown, primary: primary}) do
    cond do
      shown.address != primary.address -> "Open on #{primary.address}, #{connection(primary)}"
      shown.online? -> "Node connected"
      true -> "Node disconnected"
    end
  end

  defp connection(%{online?: true}), do: "which is connected"
  defp connection(_primary), do: "which is disconnected too"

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
