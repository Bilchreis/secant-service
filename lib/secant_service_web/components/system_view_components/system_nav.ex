defmodule SecantServiceWeb.SystemViewComponents.SystemNav do
  @moduledoc """
  Navigation of the live system view (`SecantServiceWeb.SystemNav` builds its
  entries and tabs): tabs for the top-level systems of all nodes, one per
  equipment id and system, styled like the dashboard's node list and with the
  same dropdown to choose a node, and a menu for the subsystems of the system
  on screen. All link to live views with `navigate`. Also the nodes and
  problems of a system spread over several nodes
  (`SecantServiceWeb.DistributedSystems`), on its view and the Systems page.
  """
  use Phoenix.Component

  use SecantServiceWeb, :verified_routes

  import SecantServiceWeb.Components.LocalTime
  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.NodeGroupComponents

  alias SecantService.NodeGroups
  alias SecantService.Util
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.SystemView.Widgets

  attr :tabs, :list, required: true, doc: "`SecantServiceWeb.SystemNav.tabs/2`"
  attr :current, :string, default: nil, doc: "key of the entry on screen"
  attr :address, :string, default: nil, doc: "address of the node on screen"

  @doc """
  One tab per equipment id and top-level system. It shows the node on screen
  or else its primary one, and opens the primary one; with several nodes a
  dropdown opens the system on each of them. A distributed system has a tab of
  its own.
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
          navigate={SystemNav.view_path(primary.address, primary.target)}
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
              navigate={SystemNav.view_path(member.address, member.target)}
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
      shown.address == DistributedSystems.address() -> distributed_title(shown)
      shown.address != primary.address -> "Open on #{primary.address}, #{connection(primary)}"
      shown.online? -> "Node connected"
      true -> "Node disconnected"
    end
  end

  defp distributed_title(%{online?: true}), do: "All nodes connected"
  defp distributed_title(_entry), do: "Not all nodes are connected"

  defp connection(%{online?: true}), do: "which is connected"
  defp connection(_primary), do: "which is disconnected too"

  attr :entry, :map, default: nil, doc: "the entry of the system on screen"
  attr :local_name, :string, required: true, doc: "the system on screen"

  attr :path, :any,
    default: nil,
    doc: "gives the address to open for a local name, that of the live view without it"

  attr :nodes, :integer, default: nil, doc: "of a system spread over several nodes, how many"

  @doc "The subsystem menu: shown when a system other than the one on screen has a view."
  def subsystem_menu(assigns) do
    assigns =
      update(
        assigns,
        :path,
        &(&1 || fn name -> SystemNav.view_path(assigns.entry.address, name) end)
      )

    ~H"""
    <div :if={menu?(@entry, @local_name)} id="subsystem-menu" class="dropdown">
      <div
        tabindex="0"
        role="button"
        aria-haspopup="menu"
        aria-label={"Switch subsystem of #{@entry.local_name}#{@nodes && ", spread over " <> nodes(@nodes)}"}
        class="btn btn-xs border-line bg-transparent font-mono font-normal"
      >
        <.system_icon nodes={@nodes} class="size-3.5 text-muted" />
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
              navigate={@path.(member.local_name)}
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

  @doc """
  The nodes a distributed system is assembled from, each leading to its
  dashboard, and those that are missing. One that is not connected can be
  forgotten, and the system when no two are; the page needs
  `SecantServiceWeb.SystemsLive.Forget` for that.
  """
  def contributors(assigns) do
    ~H"""
    <ul class="flex flex-wrap items-center gap-1.5 text-[11px]" aria-label="Nodes" data-contributors>
      <li :for={node <- @listed.contributors} class="inline-flex items-center">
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
        <.forget_node
          :if={@listed.known? and not node.connected?}
          root={@listed.root}
          name={node.equipment_id || node.address}
        />
      </li>
      <li
        :for={equipment_id <- @listed.missing}
        title="This node contributed earlier and is gone"
        data-missing={equipment_id}
        class="inline-flex items-center gap-1.5 rounded-full border border-dashed border-warning/60 px-2 py-0.5 font-mono text-muted"
      >
        <.icon name="hero-exclamation-triangle-micro" class="size-3 text-warning" />
        <span>
          {equipment_id} missing<span :if={@listed.last_seen[equipment_id]}>
            since
            <.local_time
              id={"missing-since-" <> dom_id(@listed.root <> "/" <> equipment_id)}
              at={@listed.last_seen[equipment_id]}
            />
          </span>
        </span>
        <.forget_node root={@listed.root} name={equipment_id} />
      </li>
      <li :if={forgettable?(@listed)}>
        <button
          type="button"
          phx-click="forget_system"
          phx-value-root={@listed.root}
          data-forget-system={@listed.root}
          data-confirm={"Forget #{@listed.root}? All recordings are kept. It comes back by itself once two connected nodes declare it."}
          class="btn btn-xs btn-ghost font-normal text-muted"
        >
          Forget system
        </button>
      </li>
    </ul>
    """
  end

  # with two connected it would be remembered again at once
  defp forgettable?(listed),
    do: listed.known? and Enum.count(listed.contributors, & &1.connected?) < 2

  attr :root, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, default: nil

  defp forget_node(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="forget_node"
      phx-value-root={@root}
      phx-value-name={@name}
      data-forget={@name}
      data-confirm={"Forget #{@name}? It then no longer belongs to #{@root}. Its recordings are kept, and it belongs to it again once it connects with its part."}
      title={"Forget #{@name}"}
      aria-label={"Forget #{@name}"}
      class={[
        "btn btn-xs",
        if(@label, do: "btn-outline", else: "btn-ghost btn-circle size-5 min-h-0")
      ]}
    >
      {@label}
      <.icon :if={!@label} name="hero-x-mark-micro" class="size-3" />
    </button>
    """
  end

  attr :conflict, :map, required: true, doc: "`t:DistributedSystems.conflict/0`"
  attr :root, :string, required: true

  @doc "Why a distributed system is locked, which nodes are concerned, and what ends it."
  def conflict(assigns) do
    %{parties: parties, belongs: belongs} = assigns.conflict
    names = Enum.map(parties, & &1.name)
    outsiders = if belongs == [], do: [], else: names -- belongs
    assigns = assign(assigns, outsiders: outsiders, insiders: names -- outsiders)

    ~H"""
    <div
      role="alert"
      data-conflict={@root}
      class="w-full rounded-box border border-error bg-error/10 px-4 py-3 text-left text-sm"
    >
      <p class="flex items-center gap-2 font-semibold">
        <.icon name="hero-lock-closed-micro" class="size-4 shrink-0 text-error" />
        {@root} is locked: its nodes contradict each other
      </p>
      <.problems problems={@conflict.reasons} max={3} />
      <p :if={@outsiders != []} class="mt-2" data-outsiders>
        <span class="font-mono">{Enum.join(@conflict.belongs, ", ")}</span>
        {if(match?([_], @conflict.belongs), do: "belongs", else: "belong")} to it,
        <span class="font-mono">{Enum.join(@outsiders, ", ")}</span>
        {if(match?([_], @outsiders), do: "does", else: "do")} not.
        Switch off what does not belong, or give its system another name.
      </p>
      <p :if={@outsiders == []} class="mt-2">
        Correct or switch off one of <span class="font-mono">{Enum.join(@insiders, ", ")}</span>, or give
        its system another name if it is not the same one.
      </p>
      <p
        :for={name <- @conflict.forget}
        class="mt-1 flex flex-wrap items-center gap-x-2 gap-y-1"
      >
        <span>If <span class="font-mono">{name}</span> was replaced:</span>
        <.forget_node root={@root} name={name} label={"Forget #{name}"} />
      </p>
      <p class="mt-1 text-muted">
        Until then nothing but stop is sent from here. The nodes' dashboards still work.
      </p>
    </div>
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
  attr :max, :integer, default: 5

  @doc "Why the parts of a distributed system cannot be assembled: the first few reasons."
  def problems(assigns) do
    assigns = assign(assigns, :more, length(assigns.problems) - assigns.max)

    ~H"""
    <ul class="mt-2 flex flex-col gap-1 text-left text-sm" data-problems>
      <li :for={problem <- Enum.take(@problems, @max)} class="flex items-start gap-1.5">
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

  defp menu?(nil, _local_name), do: false

  defp menu?(entry, local_name),
    do: Enum.any?(entry.members, &(&1.view? and &1.local_name != local_name))

  defp indent(depth), do: "padding-left: #{0.75 + depth}rem"

  @doc "A DOM id part for a system key."
  def dom_id(key), do: Base.encode16(key, case: :lower)
end
