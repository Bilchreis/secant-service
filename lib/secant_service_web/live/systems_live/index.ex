defmodule SecantServiceWeb.SystemsLive.Index do
  @moduledoc """
  The Systems page: every SECoP system (RFC-104) declared by a node with
  running services, its subsystems marked, and whether a view matches. A
  system with a view links to its live view.

  It holds one description per node, read from the node's services when they
  start, and matches them again when the system definitions load; it never
  subscribes to values.

  Subsystems are collapsed under the systems containing them until those are
  expanded; which ones are expanded is kept per page, by node address and
  local name, so it survives nodes coming and going.
  """
  use SecantServiceWeb, :live_view

  alias SecantService.NodeValues
  alias SecantService.Topics
  alias SecantServiceWeb.Systems

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
    end

    nodes =
      for node_id <- SecantService.NodeSupervisor.list_node_id_services(),
          {:ok, node} <- [NodeValues.get_node_db(node_id)],
          into: %{},
          do: {node_id, node}

    {:ok,
     socket
     |> assign(:page_title, "Systems")
     |> assign(:nodes, nodes)
     |> assign(:expanded, MapSet.new())
     |> assign_rows()}
  end

  @impl true
  def handle_info({:node_services_ready, node_id, _uuid}, socket) do
    nodes =
      case NodeValues.get_node_db(node_id) do
        {:ok, node} -> Map.put(socket.assigns.nodes, node_id, node)
        _ -> Map.delete(socket.assigns.nodes, node_id)
      end

    {:noreply, socket |> assign(:nodes, nodes) |> assign_rows()}
  end

  def handle_info({:node_services_stopped, node_id}, socket) do
    {:noreply,
     socket |> assign(:nodes, Map.delete(socket.assigns.nodes, node_id)) |> assign_rows()}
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

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # one group per node with systems, by node address
  defp assign_rows(socket) do
    groups =
      socket.assigns.nodes
      |> Enum.map(fn {node_id, node} -> {Topics.node_address(node_id), node} end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.flat_map(fn {address, node} ->
        views = Systems.views(node)

        case flatten(SecantService.Systems.tree(node), []) do
          [] ->
            []

          rows ->
            [
              %{
                address: address,
                node: node,
                rows: Enum.map(rows, &Map.put(&1, :view?, is_map_key(views, &1.local_name)))
              }
            ]
        end
      end)

    assign(socket, :groups, groups)
  end

  # the rows of a node's system trees, each subsystem after its container,
  # with the local names of the systems containing it (outermost first)
  defp flatten(trees, ancestors) do
    Enum.flat_map(trees, fn tree ->
      if tree.repeat? do
        []
      else
        subsystems = Enum.map(tree.subsystems, &elem(&1, 1))

        row = %{
          local_name: tree.local_name,
          reference: "#{tree.system}:#{tree.version}",
          description: tree.description,
          parent: List.last(ancestors),
          ancestors: ancestors,
          subsystems: Enum.count(subsystems, &(not &1.repeat?))
        }

        [row | flatten(subsystems, ancestors ++ [tree.local_name])]
      end
    end)
  end

  defp key(address, local_name), do: address <> "/" <> local_name

  # shown when every system containing it is expanded
  defp shown?(row, address, expanded),
    do: Enum.all?(row.ancestors, &MapSet.member?(expanded, key(address, &1)))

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
          id={"systems-node-" <> Base.encode16(group.address, case: :lower)}
          class="rounded-box border border-line bg-base-100"
        >
          <div class="flex items-baseline gap-2 border-b border-line px-4 py-2.5">
            <span class="font-semibold">{group.node.equipment_id}</span>
            <span class="font-mono text-xs text-muted">{group.address}</span>
          </div>
          <ul class="divide-y divide-line">
            <li
              :for={row <- group.rows}
              id={"system-" <> Base.encode16(key(group.address, row.local_name), case: :lower)}
              data-local-name={row.local_name}
              hidden={not shown?(row, group.address, @expanded)}
              class="flex items-center gap-3 py-2.5 pr-4"
              style={"padding-left: #{1 + length(row.ancestors) * 1.5}rem"}
            >
              <button
                :if={row.subsystems > 0}
                type="button"
                phx-click="toggle_system"
                phx-value-key={key(group.address, row.local_name)}
                aria-expanded={
                  to_string(MapSet.member?(@expanded, key(group.address, row.local_name)))
                }
                title={"#{row.subsystems} subsystems"}
                data-toggle
                class="btn btn-ghost btn-xs btn-square -ml-1 text-muted"
              >
                <span class={[
                  "flex transition-transform",
                  MapSet.member?(@expanded, key(group.address, row.local_name)) && "rotate-90"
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
                  navigate={~p"/systems/#{group.address}/#{row.local_name}"}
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
end
