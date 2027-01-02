defmodule SecantServiceWeb.SystemsLive.Index do
  @moduledoc """
  The Systems page: the SECoP systems (RFC-104) declared by the nodes with
  running services, their subsystems marked, and whether a view matches. A
  system with a view links to its live view.

  ## Sections

  Nodes with the same equipment id share a section, which lists the systems of
  one of them (`SecantService.NodeGroups`): the first online one, or with none
  online the last to disconnect. A dropdown chooses another one. The choice is
  kept per page for as long as the node is listed, whatever connects
  meanwhile. A node without an equipment id has a section of its own, and one
  that declares no systems is left out.

  The page holds one description per node, read from the node's services when
  they start, and matches them again when the system definitions load. The
  connection states come from the client's `state_change` and `new_node`
  messages. It never subscribes to values.

  ## Distributed systems

  Systems spread over several nodes (`SecantServiceWeb.DistributedSystems`)
  come first, assembled, with the nodes they are on; the parts of an
  assembled one are not listed again with their nodes. One whose parts do not
  fit together shows why, and its parts stay with the nodes. Remembered ones
  that no running node declares are only listed with the recordings
  (`SecantServiceWeb.SystemRecordingsLive.Index`).

  ## Subsystems

  Subsystems are collapsed under the systems containing them until those are
  expanded; which ones are expanded is kept per page, by section and local
  name, so it survives nodes coming and going and choosing another node.
  """
  use SecantServiceWeb, :live_view

  on_mount SecantServiceWeb.SystemsLive.Forget

  alias SecantService.ClientNode
  alias SecantService.Model
  alias SecantService.NodeGroups
  alias SecantService.NodeValues
  alias SecantService.Topics
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemViewComponents.SystemNav, as: Nav

  import SecantServiceWeb.NodeGroupComponents

  @impl true
  def mount(_params, _session, socket) do
    # before the nodes are read, so a change in between is not missed
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.distributed_systems())
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "state_change")
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "new_node")
    end

    nodes =
      for node_id <- SecantService.NodeSupervisor.list_node_id_services(),
          {:ok, node} <- [NodeValues.get_node_db(node_id)],
          into: %{},
          do: {node_id, trim_node(node)}

    {:ok,
     socket
     |> assign(:page_title, "Systems")
     |> assign(:nodes, nodes)
     # client states by node_id; one the client does not have has none
     |> assign(:states, Model.node_states())
     # section key => address of the node the user chose
     |> assign(:chosen, %{})
     |> assign(:expanded, MapSet.new())
     |> assign_rows()}
  end

  @impl true
  def handle_info({:node_services_ready, node_id, _uuid}, socket) do
    %{nodes: nodes, states: states} = socket.assigns

    nodes =
      case NodeValues.get_node_db(node_id) do
        {:ok, node} -> Map.put(nodes, node_id, trim_node(node))
        _ -> Map.delete(nodes, node_id)
      end

    states =
      case ClientNode.last_state(node_id) do
        {:ok, state} -> Map.put(states, node_id, Model.node_summary(state))
        :error -> states
      end

    {:noreply, socket |> assign(nodes: nodes, states: states) |> assign_rows()}
  end

  # its services may be about to start again, so a choice of it is kept
  def handle_info({:node_services_stopped, node_id}, socket) do
    {:noreply,
     socket |> assign(:nodes, Map.delete(socket.assigns.nodes, node_id)) |> assign_rows()}
  end

  def handle_info({:node_closed, node_id}, socket) do
    %{nodes: nodes, states: states, chosen: chosen} = socket.assigns
    address = Topics.node_address(node_id)

    {:noreply,
     socket
     |> assign(
       nodes: Map.delete(nodes, node_id),
       states: Map.delete(states, node_id),
       chosen: Map.reject(chosen, fn {_key, chosen} -> chosen == address end)
     )
     |> assign_rows()}
  end

  def handle_info({event, _pubsub_topic, %{} = state}, socket)
      when event in [:state_change, :new_node] do
    states = Map.put(socket.assigns.states, state.node_id, Model.node_summary(state))
    {:noreply, socket |> assign(:states, states) |> assign_groups()}
  end

  # new definitions: match the descriptions held again
  def handle_info({:system_definitions, _generation}, socket),
    do: {:noreply, assign_rows(socket)}

  def handle_info(:distributed_systems, socket), do: {:noreply, assign_rows(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("toggle_system", %{"key" => key}, socket) when is_binary(key) do
    expanded = socket.assigns.expanded

    expanded =
      if MapSet.member?(expanded, key),
        do: MapSet.delete(expanded, key),
        else: MapSet.put(expanded, key)

    {:noreply, assign(socket, :expanded, expanded)}
  end

  def handle_event("choose_node", %{"address" => address}, socket) do
    case Enum.find(socket.assigns.members, &(&1.address == address)) do
      nil ->
        {:noreply, socket}

      member ->
        chosen = Map.put(socket.assigns.chosen, NodeGroups.key(member), address)
        {:noreply, socket |> assign(:chosen, chosen) |> assign_groups()}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # the distributed systems, and the nodes that declare others, with their rows
  defp assign_rows(socket) do
    distributed = DistributedSystems.list()
    hidden = DistributedSystems.hidden(distributed)

    members =
      for {node_id, node} <- socket.assigns.nodes,
          address = Topics.node_address(node_id),
          rows = own_rows(node, address, distributed, hidden),
          rows != [],
          do: %{
            node_id: node_id,
            address: address,
            equipment_id: node.equipment_id,
            uuid: node.uuid,
            rows: rows
          }

    distributed = Enum.reject(distributed, &(&1.contributors == [] and &1.conflict == nil))

    socket
    |> assign(members: members, distributed: distributed)
    |> assign_groups()
  end

  # without the parts of assembled systems
  defp own_rows(node, address, distributed, hidden) do
    node
    |> SystemNav.rows(Systems.views(node), DistributedSystems.parts(distributed, address))
    |> Enum.reject(fn row ->
      MapSet.member?(hidden, {address, List.first(row.ancestors) || row.local_name})
    end)
  end

  # one section per equipment id, in that order, each showing the chosen node
  # or else its primary one
  defp assign_groups(socket) do
    %{members: members, states: states, chosen: chosen} = socket.assigns

    groups =
      members
      |> Enum.map(&Map.merge(&1, SystemNav.connection(states[&1.node_id], &1.uuid)))
      |> NodeGroups.group(nil)
      |> Enum.map(fn group ->
        shown = Enum.find(group.members, group.primary, &(&1.address == chosen[group.key]))
        %{group | shown: shown}
      end)
      |> Enum.sort_by(&NodeGroups.sort_name(&1.shown))

    assign(socket, :groups, groups)
  end

  # names a system of the section with the key `section`, whichever node it shows
  defp expand_key(section, local_name), do: NodeGroups.dom_id({section, local_name})

  defp expanded?(section, local_name, expanded),
    do: MapSet.member?(expanded, expand_key(section, local_name))

  # shown when every system containing it is expanded
  defp shown?(row, section, expanded),
    do: Enum.all?(row.ancestors, &expanded?(section, &1, expanded))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:systems} title="Systems">
      <:subtitle>
        What the equipment is part of. Open a view to see and operate a whole setup at once; those
        that are off are listed with their <.link
          navigate={~p"/browse/systems"}
          class="link"
          id="systems-to-recordings"
        >recordings</.link>.
      </:subtitle>
      <div class="grid grid-cols-1 items-start gap-4 xl:grid-cols-2 min-[120rem]:grid-cols-3 min-[160rem]:grid-cols-4">
        <div
          :if={@groups == [] and @distributed == []}
          id="systems-empty"
          class="sc-empty col-span-full"
        >
          <.icon name="hero-squares-2x2" class="size-8 text-muted" />
          <p class="mt-2 font-semibold">No connected node declares systems</p>
          <p class="mt-1 text-sm text-muted">
            Nodes list their systems in the <span class="font-mono">systems</span> property.
          </p>
          <.link navigate={~p"/dashboard"} class="btn btn-sm btn-ghost mt-3" id="systems-to-dashboard">
            Go to the dashboard
          </.link>
        </div>

        <section
          :for={system <- @distributed}
          :key={system.root}
          id={"systems-distributed-" <> Base.encode16(system.root, case: :lower)}
          class="sc-panel"
        >
          <div class="flex flex-wrap items-center gap-x-3 gap-y-1.5 border-b border-line px-4 py-2.5">
            <span class="text-base font-semibold"><.tech_name name={system.root} /></span>
            <span class="sc-chip" title="Its parts are provided by several nodes">spread over several nodes</span>
            <span class="flex-1"></span>
            <.history_link :if={system.known?} root={system.root} />
            <Nav.contributors listed={system} />
          </div>
          <div :if={system.conflict} class="px-4 py-3">
            <Nav.conflict conflict={system.conflict} root={system.root} />
          </div>
          <div :if={!system.conflict and system.problems ++ system.notices != []} class="px-4 py-3">
            <Nav.problems problems={system.problems ++ system.notices} />
          </div>
          <.system_rows
            :if={system.problems == []}
            section={{:node, DistributedSystems.address()}}
            address={DistributedSystems.address()}
            rows={system.rows}
            expanded={@expanded}
          />
        </section>

        <section
          :for={group <- @groups}
          :key={group.key}
          id={"systems-group-" <> NodeGroups.dom_id(group.key)}
          data-address={group.shown.address}
          tabindex="-1"
          class="sc-panel outline-none"
        >
          <div class="relative flex items-stretch border-b border-line">
            <div class="flex min-w-0 flex-1 flex-wrap items-center gap-x-3 gap-y-0.5 px-4 py-2.5">
              <span :if={group.shown.equipment_id not in [nil, ""]} class="text-base font-semibold">
                <.tech_name name={group.shown.equipment_id} />
              </span>
              <span class="flex items-center gap-2 text-xs text-muted">
                <.member_dot member={group.shown} />
                <span class="sc-adv font-mono">{group.shown.address}</span>
                <span data-node-status>
                  <.member_status
                    id={"systems-since-" <> NodeGroups.dom_id(group.key)}
                    member={group.shown}
                  />
                </span>
              </span>
              <.online_hint group={group} />
            </div>
            <.member_dropdown
              :if={length(group.members) > 1}
              id={"systems-dropdown-" <> NodeGroups.dom_id(group.key)}
              label={"Choose one of the #{length(group.members)} nodes of #{group.shown.equipment_id}"}
              members={group.members}
              current={group.shown.address}
              class="border-l border-line"
              panel_class="right-0 w-80 max-w-full"
            >
              <:item :let={member}>
                <button
                  type="button"
                  id={"systems-node-" <> member.address}
                  phx-click={
                    JS.push("choose_node")
                    |> JS.focus(to: "#systems-group-" <> NodeGroups.dom_id(group.key))
                  }
                  phx-value-address={member.address}
                  aria-current={member.address == group.shown.address && "true"}
                  class={item_class()}
                >
                  <.member_label
                    id={"systems-node-since-" <> member.address}
                    member={member}
                    current={group.shown.address}
                  />
                </button>
              </:item>
            </.member_dropdown>
          </div>
          <.system_rows
            section={group.key}
            address={group.shown.address}
            rows={group.shown.rows}
            expanded={@expanded}
          />
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :root, :string, required: true

  defp history_link(assigns) do
    ~H"""
    <.link navigate={SystemNav.history_path(@root)} data-history={@root} class="btn btn-xs btn-ghost">
      <.icon name="hero-clock-micro" class="size-4" /> History
    </.link>
    """
  end

  attr :section, :any, required: true, doc: "the key of the section, for what is expanded"
  attr :address, :string, required: true, doc: "of the node, or `DistributedSystems.address/0`"
  attr :rows, :list, required: true
  attr :expanded, :any, required: true

  defp system_rows(assigns) do
    ~H"""
    <ul>
      <li
        :for={row <- @rows}
        :key={row.local_name}
        id={"system-" <> Base.encode16(SystemNav.key(@address, row.local_name), case: :lower)}
        data-local-name={row.local_name}
        hidden={not shown?(row, @section, @expanded)}
        class="flex items-center gap-3 border-t border-line py-2.5 pr-4 first:border-t-0"
        style={"padding-left: #{1 + length(row.ancestors) * 1.5}rem"}
      >
        <button
          :if={row.subsystems > 0}
          type="button"
          phx-click="toggle_system"
          phx-value-key={expand_key(@section, row.local_name)}
          aria-expanded={to_string(expanded?(@section, row.local_name, @expanded))}
          aria-label={"Toggle subsystems of #{row.local_name}"}
          title={"#{row.subsystems} #{if(row.subsystems == 1, do: "subsystem", else: "subsystems")}"}
          data-toggle
          class="btn btn-ghost btn-xs btn-square -ml-1 text-muted"
        >
          <span class={[
            "flex transition-transform",
            expanded?(@section, row.local_name, @expanded) && "rotate-90"
          ]}>
            <.icon name="hero-chevron-right-micro" class="size-4" />
          </span>
        </button>
        <span :if={row.subsystems == 0} class="w-6 -ml-1 shrink-0"></span>
        <Nav.thumbnail drawing={row.drawing} name={Nav.label(@address, row.local_name)} />
        <div class="min-w-0 flex-1">
          <div class="flex flex-wrap items-center gap-2">
            <span class="font-semibold"><.tech_name name={Nav.label(@address, row.local_name)} /></span>
            <span class="sc-adv rounded bg-base-300 px-1.5 py-px font-mono text-xs">
              {row.reference}
            </span>
            <span :if={row.parent} class="text-xs text-muted" data-parent={row.parent}>
              part of <.tech_name name={Nav.label(@address, row.parent)} />
            </span>
            <span :if={row.subsystems > 0} class="text-xs text-muted">
              {row.subsystems} {if(row.subsystems == 1, do: "subsystem", else: "subsystems")}
            </span>
          </div>
          <p :if={row.description} class="truncate text-sm text-muted">{row.description}</p>
        </div>
        <%= if row.view? do %>
          <.link
            navigate={SystemNav.view_path(@address, row.local_name)}
            class={["btn btn-sm", if(row.ancestors == [], do: "btn-primary", else: "sc-btn")]}
            data-view-link
          >
            Open view <.icon name="hero-arrow-right-micro" class="size-4" />
          </.link>
        <% else %>
          <span class="text-xs text-muted" data-no-view>no view</span>
        <% end %>
      </li>
    </ul>
    """
  end

  # Drop large description/export blobs not used by the systems list
  defp trim_node(node) do
    %{
      node
      | describe_message: nil,
        describe_message_raw: nil,
        ophyd_class: nil,
        check_result: nil
    }
  end
end
