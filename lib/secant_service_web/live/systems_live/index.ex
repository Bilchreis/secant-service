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
  connection states come from the client's `state_change` messages. It never
  subscribes to values.

  ## Subsystems

  Subsystems are collapsed under the systems containing them until those are
  expanded; which ones are expanded is kept per page, by section and local
  name, so it survives nodes coming and going and choosing another node.
  """
  use SecantServiceWeb, :live_view

  alias SecantService.Model
  alias SecantService.NodeControl
  alias SecantService.NodeGroups
  alias SecantService.NodeValues
  alias SecantService.Topics
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems

  import SecantServiceWeb.NodeGroupComponents

  @impl true
  def mount(_params, _session, socket) do
    # before the nodes are read, so a change in between is not missed
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
      Phoenix.PubSub.subscribe(:secant_client_pubsub, "state_change")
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
     # client states by node_id; a node that did not answer has none
     |> assign(:states, Model.get_initial_model().active_nodes)
     # section key => address of the node the user chose
     |> assign(:chosen, %{})
     |> assign(:expanded, MapSet.new())
     |> assign_rows()}
  end

  @client_state_timeout_ms 500

  @impl true
  def handle_info({:node_services_ready, node_id, _uuid}, socket) do
    %{nodes: nodes, states: states} = socket.assigns

    nodes =
      case NodeValues.get_node_db(node_id) do
        {:ok, node} -> Map.put(nodes, node_id, trim_node(node))
        _ -> Map.delete(nodes, node_id)
      end

    # a new node is announced without a state_change
    states =
      case NodeControl.client_state(node_id, @client_state_timeout_ms) do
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

  def handle_info({:state_change, _pubsub_topic, state}, socket) do
    states = Map.put(socket.assigns.states, state.node_id, Model.node_summary(state))
    {:noreply, socket |> assign(:states, states) |> assign_groups()}
  end

  # new definitions: match the descriptions held again
  def handle_info({:system_definitions, _generation}, socket),
    do: {:noreply, assign_rows(socket)}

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

  # the nodes that declare systems, with their rows
  defp assign_rows(socket) do
    members =
      for {node_id, node} <- socket.assigns.nodes,
          rows = SystemNav.rows(node, Systems.views(node)),
          rows != [],
          do: %{
            node_id: node_id,
            address: Topics.node_address(node_id),
            equipment_id: node.equipment_id,
            uuid: node.uuid,
            rows: rows
          }

    socket |> assign(:members, members) |> assign_groups()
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

  # names a system of a section, whichever node it shows
  defp expand_key(group, local_name), do: NodeGroups.dom_id({group.key, local_name})

  defp expanded?(group, local_name, expanded),
    do: MapSet.member?(expanded, expand_key(group, local_name))

  # shown when every system containing it is expanded
  defp shown?(row, group, expanded), do: Enum.all?(row.ancestors, &expanded?(group, &1, expanded))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:systems}>
      <div class="mx-auto flex max-w-5xl flex-col gap-5">
        <header>
          <h1 class="text-xl font-bold tracking-tight">Systems</h1>
          <p class="text-sm text-muted">
            The SECoP systems of the connected nodes. A system with a view opens live.
          </p>
        </header>

        <div
          :if={@groups == []}
          id="systems-empty"
          class="rounded-box border border-dashed border-line px-6 py-10 text-center"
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
          :for={group <- @groups}
          id={"systems-group-" <> NodeGroups.dom_id(group.key)}
          data-address={group.shown.address}
          tabindex="-1"
          class="rounded-box border border-line bg-base-100 outline-none"
        >
          <div class="relative flex items-stretch border-b border-line">
            <div class="flex min-w-0 flex-1 flex-wrap items-center gap-x-3 gap-y-0.5 px-4 py-2.5">
              <span :if={group.shown.equipment_id not in [nil, ""]} class="font-semibold">
                {group.shown.equipment_id}
              </span>
              <span class="flex items-center gap-2 text-xs text-muted">
                <.member_dot member={group.shown} />
                <span class="font-mono">{group.shown.address}</span>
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
          <ul class="divide-y divide-line">
            <li
              :for={row <- group.shown.rows}
              id={"system-" <> Base.encode16(SystemNav.key(group.shown.address, row.local_name), case: :lower)}
              data-local-name={row.local_name}
              hidden={not shown?(row, group, @expanded)}
              class="flex items-center gap-3 py-2.5 pr-4"
              style={"padding-left: #{1 + length(row.ancestors) * 1.5}rem"}
            >
              <button
                :if={row.subsystems > 0}
                type="button"
                phx-click="toggle_system"
                phx-value-key={expand_key(group, row.local_name)}
                aria-expanded={to_string(expanded?(group, row.local_name, @expanded))}
                aria-label={"Toggle subsystems of #{row.local_name}"}
                title={"#{row.subsystems} #{if(row.subsystems == 1, do: "subsystem", else: "subsystems")}"}
                data-toggle
                class="btn btn-ghost btn-xs btn-square -ml-1 text-muted"
              >
                <span class={[
                  "flex transition-transform",
                  expanded?(group, row.local_name, @expanded) && "rotate-90"
                ]}>
                  <.icon name="hero-chevron-right-micro" class="size-4" />
                </span>
              </button>
              <span :if={row.subsystems == 0} class="w-5 -ml-1 shrink-0"></span>
              <div class="min-w-0 flex-1">
                <div class="flex flex-wrap items-center gap-2">
                  <span class="font-mono font-semibold">{row.local_name}</span>
                  <span class="rounded bg-base-300 px-1.5 py-px font-mono text-[11px]">
                    {row.reference}
                  </span>
                  <span :if={row.parent} class="text-xs text-muted" data-parent={row.parent}>
                    part of <span class="font-mono">{row.parent}</span>
                  </span>
                  <span :if={row.subsystems > 0} class="text-xs text-muted">
                    {row.subsystems} {if(row.subsystems == 1, do: "subsystem", else: "subsystems")}
                  </span>
                </div>
                <p :if={row.description} class="truncate text-sm text-muted">{row.description}</p>
              </div>
              <%= if row.view? do %>
                <.link
                  navigate={~p"/systems/#{group.shown.address}/#{row.local_name}"}
                  class="btn btn-sm btn-primary btn-outline"
                  data-view-link
                >
                  Open view <.icon name="hero-arrow-right-micro" class="size-4" />
                </.link>
              <% else %>
                <span class="text-xs text-muted" data-no-view>no view</span>
              <% end %>
            </li>
          </ul>
        </section>
      </div>
    </Layouts.app>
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
