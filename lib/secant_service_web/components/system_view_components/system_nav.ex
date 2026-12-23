defmodule SecantServiceWeb.SystemViewComponents.SystemNav do
  @moduledoc """
  Navigation of the live system view (`SecantServiceWeb.SystemNav` builds its
  entries): tabs for the top-level systems of every node, styled like the
  dashboard's node tabs, and a menu for the subsystems of the system on
  screen. Both link to live views with `navigate`. Also the nodes and
  problems of a system spread over several nodes
  (`SecantServiceWeb.DistributedSystems`), on its view and the Systems page.
  """
  use Phoenix.Component

  use SecantServiceWeb, :verified_routes

  import SecantServiceWeb.CoreComponents

  alias SecantService.Util
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemView.Widgets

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
        title={tab_title(entry)}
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
        {label(@entry.address, @local_name)}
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
              {label(@entry.address, member.local_name)}
            </.link>
          <% else %>
            <span
              id={"subsystem-" <> dom_id(member.key)}
              data-label
              class="menu-disabled font-mono text-muted"
              style={indent(member.depth)}
            >
              {label(@entry.address, member.local_name)}
            </span>
          <% end %>
        </li>
      </ul>
    </div>
    """
  end

  attr :listed, :map, required: true, doc: "one of `DistributedSystems.list/0`"

  @doc "The nodes a distributed system is assembled from, each leading to its dashboard."
  def contributors(assigns) do
    ~H"""
    <ul class="flex flex-wrap items-center gap-1.5 text-[11px]" aria-label="Nodes" data-contributors>
      <li :for={node <- @listed.contributors}>
        <.link
          navigate={~p"/dashboard?#{%{node: node.address}}"}
          title={"#{node.address}, #{if(node.connected?, do: "connected", else: "disconnected")}"}
          data-contributor={node.equipment_id}
          data-connected={to_string(node.connected?)}
          class="inline-flex items-center gap-1.5 rounded-full border border-line px-2 py-0.5 font-mono transition-colors hover:bg-base-300"
        >
          <span :if={node.connected?} class="size-2 rounded-full bg-st-idle-fill"></span>
          <%!-- the icon that marks this node's values in the view --%>
          <.icon
            :if={!node.connected?}
            name="hero-signal-slash-micro"
            class="sv-offline-icon size-3"
          />
          {node.equipment_id || node.address}
        </.link>
      </li>
      <li
        :for={equipment_id <- @listed.missing}
        title="This node contributed earlier and is gone"
        data-missing={equipment_id}
        class="inline-flex items-center gap-1.5 rounded-full border border-dashed border-warning/60 px-2 py-0.5 font-mono text-muted"
      >
        <.icon name="hero-exclamation-triangle-micro" class="size-3 text-warning" />
        {equipment_id} missing
      </li>
    </ul>
    """
  end

  attr :sys, :map, required: true, doc: "the view's `SystemView.Context`"

  @doc "How many parts of the system on screen are marked as missing, and which."
  def missing_parts(assigns) do
    assigns = assign(assigns, :roles, Widgets.missing_roles(assigns.sys))

    ~H"""
    <span
      :if={@roles != []}
      id="system-missing-parts"
      data-count={length(@roles)}
      title={Enum.join(@roles, ", ")}
      class="inline-flex max-w-full min-w-0 items-center gap-1.5 rounded-full border border-dashed border-warning/60 px-2.5 py-0.5 text-[11px]"
    >
      <.icon name="hero-exclamation-triangle-micro" class="size-3 shrink-0 text-warning" />
      <span class="shrink-0">
        {length(@roles)} {if(length(@roles) == 1, do: "part", else: "parts")} missing:
      </span>
      <span class="max-w-md truncate font-mono text-muted">{Enum.join(@roles, ", ")}</span>
    </span>
    """
  end

  attr :lacking, :list, required: true, doc: "`SecantServiceWeb.Systems.lacking/2`"
  attr :nobody, :string, required: true, doc: "says of a role that it is absent"

  attr :left, :map,
    default: %{},
    doc: "role path → the node that provided it until it left"

  @doc "What a system lacks for its view: the required roles, or their parameters."
  def lacking(assigns) do
    ~H"""
    <p class="mt-1 text-sm text-muted">The view needs:</p>
    <ul class="mt-2 flex flex-col gap-1 text-left text-sm" data-lacking>
      <li :for={{role, lacks} <- @lacking} data-role={role} class="flex items-start gap-1.5">
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0 text-warning" />
        <span class="min-w-0 break-words">
          <span class="font-mono font-semibold">{role}</span>,
          <%= cond do %>
            <% lacks != :absent -> %>
              whose module has no <span class="font-mono">{Enum.join(lacks, ", ")}</span>
            <% is_map_key(@left, role) -> %>
              which went with the node <span class="font-mono">{@left[role]}</span>
            <% true -> %>
              {@nobody}
          <% end %>
        </span>
      </li>
    </ul>
    """
  end

  attr :problems, :list, required: true

  @doc "Why the parts of a distributed system cannot be assembled: the first few reasons."
  def problems(assigns) do
    assigns = assign(assigns, :more, length(assigns.problems) - 5)

    ~H"""
    <ul class="mt-2 flex flex-col gap-1 text-left text-sm" data-problems>
      <li :for={problem <- Enum.take(@problems, 5)} class="flex items-start gap-1.5">
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0 text-warning" />
        <span class="break-words">{problem}</span>
      </li>
      <li :if={@more > 0} class="pl-[1.375rem] text-muted">and {@more} more</li>
    </ul>
    """
  end

  @doc """
  The name to show for a system: of a subsystem of a distributed system, which
  is named by its path, the last role.
  """
  def label(address, local_name) do
    if address == DistributedSystems.address(),
      do: local_name |> String.split(".") |> List.last(),
      else: local_name
  end

  defp tab_title(entry) do
    case {entry.address == DistributedSystems.address(), entry.connected?} do
      {false, true} -> "Node connected"
      {false, false} -> "Node disconnected"
      {true, true} -> "All nodes connected"
      {true, false} -> "Not all nodes are connected"
    end
  end

  defp menu?(nil), do: false
  defp menu?(entry), do: Enum.count(entry.members, & &1.view?) > 1

  defp indent(depth), do: "padding-left: #{0.75 + depth}rem"

  @doc "A DOM id part for a system key."
  def dom_id(key), do: Base.encode16(key, case: :lower)
end
