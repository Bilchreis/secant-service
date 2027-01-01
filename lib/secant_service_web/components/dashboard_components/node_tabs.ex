defmodule SecantServiceWeb.DashboardComponents.NodeTabs do
  @moduledoc """
  Node list of the live dashboard and the connection handshake of a node that
  is not ready yet.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS
  alias SecantService.NodeGroups
  alias SecantService.NodeManager
  alias SecantService.Topics
  alias SecantService.Util

  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.DashboardComponents, only: [handshake_error_text: 1]
  import SecantServiceWeb.NodeGroupComponents
  import SecantServiceWeb.SECoPComponents

  attr :active_nodes, :map, required: true
  attr :hidden_groups, :any, required: true, doc: "keys of the hidden groups"
  attr :current_node_id, :any, default: nil, doc: "node_id of the node shown on the page"

  @doc """
  One button per equipment id (`SecantService.NodeGroups`), opening the
  group's primary node. A group of several nodes has a dropdown to open or
  close each of them.
  """
  def node_tabs(assigns) do
    current = assigns.current_node_id && Topics.node_address(assigns.current_node_id)
    members = NodeGroups.from_nodes(assigns.active_nodes)

    {hidden, visible} =
      members
      |> NodeGroups.group(current)
      |> Enum.sort_by(&NodeGroups.sort_name(&1.shown))
      |> Enum.split_with(&MapSet.member?(assigns.hidden_groups, &1.key))

    assigns =
      assign(assigns,
        current: current,
        visible: visible,
        hidden: hidden,
        closable: count_closable(members)
      )

    ~H"""
    <nav
      id="node-tabs"
      class="relative flex flex-wrap items-center gap-2 xl:gap-1 xl:rounded-box xl:border xl:border-edge xl:bg-base-100 xl:p-1.5 xl:shadow-(--sc-shadow)"
      aria-label="Nodes"
    >
      <.node_group :for={group <- @visible} :key={group.key} group={group} current={@current} />

      <div :if={@hidden != []} class="dropdown">
        <button
          type="button"
          tabindex="0"
          id="hidden-nodes-btn"
          class="flex min-h-11 cursor-pointer items-center gap-2 rounded-lg border border-dashed xl:min-h-9 xl:w-full xl:border-transparent xl:text-sm border-line px-3 text-muted hover:bg-base-100"
        >
          <.icon name="hero-eye-slash-micro" class="size-4" /> {length(@hidden)} hidden
        </button>
        <div
          tabindex="0"
          class="dropdown-content z-40 mt-2 flex max-h-[60vh] w-64 flex-col gap-1 overflow-y-auto sc-panel p-2 shadow-xl"
        >
          <div
            :for={group <- @hidden}
            :key={group.key}
            id={"hidden-group-" <> NodeGroups.dom_id(group.key)}
            class="flex items-center justify-between gap-2 rounded px-2 py-1 hover:bg-base-200"
          >
            <span class="flex min-w-0 items-center gap-2">
              <.member_dot member={group.shown} />
              <span class="truncate">{NodeGroups.display_name(group.shown)}</span>
              <span :if={length(group.members) > 1} class="text-xs text-muted tabular-nums">
                {length(group.members)}
              </span>
            </span>
            <button
              type="button"
              phx-click="toggle_hidden"
              phx-value-group={NodeGroups.dom_id(group.key)}
              class="rounded p-1 text-muted hover:bg-base-300"
              title="Show"
              aria-label={"Show #{NodeGroups.display_name(group.shown)}"}
            >
              <.icon name="hero-eye-micro" class="size-4" />
            </button>
          </div>
        </div>
      </div>

      <button
        :if={@closable > 0}
        type="button"
        id="close-disconnected-btn"
        phx-click="ask_close"
        phx-value-all="true"
        class="flex min-h-11 cursor-pointer items-center gap-2 rounded-lg border border-dashed xl:min-h-9 xl:w-full xl:border-transparent xl:text-sm border-line px-3 text-muted transition-colors hover:bg-base-100 hover:text-base-content"
        title="Stop trying to reconnect to the disconnected nodes and remove them from the list"
      >
        <.icon name="hero-x-mark-micro" class="size-4" /> Close all disconnected ({@closable})
      </button>
    </nav>
    """
  end

  attr :group, :map, required: true
  attr :current, :string, default: nil

  defp node_group(assigns) do
    %{group: group, current: current} = assigns

    assigns =
      assign(assigns,
        id: NodeGroups.dom_id(group.key),
        name: NodeGroups.display_name(group.shown),
        current?: group.shown.address == current,
        closable: count_closable(group.members)
      )

    ~H"""
    <div
      id={"node-group-" <> @id}
      class={[
        "group flex max-w-full items-stretch rounded-lg border transition-colors sm:relative xl:w-full xl:flex-wrap",
        length(@group.members) > 1 && "sm:min-w-84 xl:min-w-0",
        if(@current?,
          do: "border-primary bg-base-100 xl:border-primary/25 xl:bg-primary/8",
          else: "border-line bg-base-100 hover:bg-base-200 xl:border-transparent"
        )
      ]}
    >
      <button
        type="button"
        id={"node-tab-" <> @group.shown.address}
        phx-click="node-select"
        phx-value-pstopic={@group.primary.address}
        aria-current={@current? && "true"}
        title={tab_title(@group)}
        class="flex min-h-11 min-w-0 flex-1 cursor-pointer xl:min-h-9 xl:py-1 items-center gap-2.5 rounded-l-lg py-1.5 pl-3 text-left"
      >
        <span class={[
          "size-2.5 shrink-0 rounded-full",
          node_state_dot(@group.shown.state, @group.shown.active)
        ]}></span>
        <span class="flex min-w-0 flex-col leading-tight">
          <span class="truncate font-semibold">{@name}</span>
          <span class="sc-adv truncate font-mono text-xs text-muted">{@group.shown.address}</span>
          <%!-- one that is fine needs no word --%>
          <span
            :if={@group.shown.state != :initialized or @group.shown.active == false}
            class="sc-plain truncate text-xs text-muted"
          >
            {node_state_word(@group.shown.state, @group.shown.active)}
          </span>
        </span>
        <.online_hint group={@group} />
      </button>
      <button
        type="button"
        phx-click="toggle_hidden"
        phx-value-group={@id}
        class="mx-1 self-center rounded p-1 text-muted opacity-0 transition-opacity group-hover:opacity-100 hover:bg-base-300 focus:opacity-100 [@media(hover:none)]:opacity-100"
        title="Hide"
        aria-label={"Hide #{@name}"}
      >
        <.icon name="hero-eye-slash-micro" class="size-4" />
      </button>
      <.member_dropdown
        :if={length(@group.members) > 1}
        id={"node-dropdown-" <> @id}
        label={"Choose one of the #{length(@group.members)} nodes of #{@name}"}
        members={@group.members}
        current={@current}
        class="border-l border-line"
      >
        <:item :let={member}>
          <%!-- moving the focus out of the dropdown closes it --%>
          <button
            type="button"
            id={"node-entry-" <> member.address}
            phx-click={JS.push("node-select") |> JS.focus(to: "#node-group-#{@id} > button")}
            phx-value-pstopic={member.address}
            aria-current={member.address == @current && "true"}
            class={item_class()}
          >
            <.member_label
              id={"node-entry-since-" <> member.address}
              member={member}
              current={@current}
            />
          </button>
        </:item>
        <:action :let={member}>
          <button
            :if={NodeManager.closable?(member)}
            type="button"
            id={"close-node-" <> member.address}
            phx-click="ask_close"
            phx-value-node={member.address}
            class="mr-1 flex shrink-0 rounded p-1.5 text-muted hover:bg-base-300 hover:text-st-error"
            title="Close this node"
            aria-label={"Close #{member.address}"}
          >
            <.icon name="hero-x-mark-micro" class="size-4" />
          </button>
        </:action>
        <:footer>
          <button
            :if={@closable > 0}
            type="button"
            id={"close-group-" <> @id}
            phx-click="ask_close"
            phx-value-group={@id}
            class="flex w-full items-center gap-2 border-t border-line px-4 py-2.5 text-left text-xs text-muted hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-x-mark-micro" class="size-4" /> Close {@closable} disconnected
          </button>
        </:footer>
      </.member_dropdown>
    </div>
    """
  end

  # names the node the button opens, when that is not the one it shows
  defp tab_title(%{shown: shown, primary: primary}) do
    if shown.address == primary.address,
      do: node_state_label(shown.state, shown.active),
      else: "Open #{primary.address} (#{node_state_label(primary.state, primary.active)})"
  end

  defp count_closable(members), do: Enum.count(members, &NodeManager.closable?/1)

  attr :node, :map, default: nil
  slot :action

  @doc """
  Shown instead of the node view while the selected node has no data: how far
  the handshake with the node got and where it hangs.
  """
  def node_unavailable(assigns) do
    assigns = assign(assigns, :steps, handshake_steps(assigns.node))

    ~H"""
    <div
      id="node-unavailable"
      role="status"
      class="flex flex-col gap-5 sc-panel px-5 py-5 text-sm"
    >
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="flex flex-col gap-1">
          <strong>
            No data from <span :if={@node} class="font-mono">{@node.pubsub_topic}</span>
            <span :if={!@node}>this node</span> yet.
          </strong>
          <span class="text-muted">
            The node shows up here once every step below is done.
          </span>
        </div>
        {render_slot(@action)}
      </div>

      <ol id="handshake-steps" class="flex flex-col sm:flex-row">
        <li
          :for={step <- @steps}
          id={"handshake-step-#{step.id}"}
          data-status={step.status}
          class="group relative flex flex-1 gap-3 pb-5 last:pb-0 sm:flex-col sm:gap-2 sm:pr-5 sm:pb-0"
        >
          <%!-- the line to the next bobble: vertical on phones, horizontal from sm --%>
          <span
            aria-hidden="true"
            class={[
              "absolute top-5 bottom-0 left-2.5 w-0.5 -translate-x-1/2 transition-colors group-last:hidden",
              "sm:top-2.5 sm:right-0 sm:bottom-auto sm:left-5 sm:h-0.5 sm:w-auto sm:translate-x-0 sm:-translate-y-1/2",
              if(step.status == :done, do: "bg-st-idle-fill", else: "bg-line")
            ]}
          ></span>
          <span class={[
            "relative z-10 flex size-5 shrink-0 items-center justify-center rounded-full border-2 bg-base-100 transition-colors",
            step_bobble_class(step.status)
          ]}>
            <.icon :if={step.status == :done} name="hero-check-micro" class="size-3.5" />
            <.icon :if={step.status == :failed} name="hero-x-mark-micro" class="size-3.5" />
            <span
              :if={step.status == :current}
              class="loading loading-spinner size-3 text-primary"
            ></span>
          </span>
          <div class="flex min-w-0 flex-col gap-0.5">
            <span class={[
              "leading-5 font-semibold",
              step.status == :pending && "text-muted",
              step.status == :failed && "text-st-error"
            ]}>
              {step.title}
            </span>
            <span class="text-xs text-muted">{step.detail}</span>
          </div>
        </li>
      </ol>
    </div>
    """
  end

  defp step_bobble_class(:done), do: "border-st-idle-fill bg-st-idle-fill text-base-100"
  defp step_bobble_class(:failed), do: "border-st-error bg-st-error text-base-100"
  defp step_bobble_class(:current), do: "border-primary"
  defp step_bobble_class(:pending), do: "border-line"

  @handshake_steps [
    connect: "Connect",
    identify: "Identify",
    describe: "Describe",
    record: "Record"
  ]

  @doc """
  The steps from finding a node to showing its data, each with a status:
  `:done`, `:current` (in progress), `:failed` (it hangs here) or `:pending`.

  `node` is the client's state of the node. A node that was not entered by hand
  has a leading `:discover` step.
  """
  def handshake_steps(node) do
    {at, status, note} = handshake_position(node)
    ids = Keyword.keys(@handshake_steps)
    at_index = Enum.find_index(ids, &(&1 == at))

    steps =
      for {{id, title}, index} <- Enum.with_index(@handshake_steps) do
        cond do
          index < at_index ->
            %{id: id, title: title, status: :done, detail: step_done_detail(id, node)}

          index == at_index ->
            %{id: id, title: title, status: status, detail: note}

          true ->
            %{id: id, title: title, status: :pending, detail: step_pending_detail(id)}
        end
      end

    discover_step(node) ++ steps
  end

  # Nodes that were not entered by hand start one step earlier: discovery found
  # them, or they were known when the service started
  defp discover_step(%{manual: false}) do
    [
      %{
        id: :discover,
        title: "Find",
        status: :done,
        detail: "Found by a discovery scan, or known from before."
      }
    ]
  end

  defp discover_step(_node), do: []

  # {step the node is at, status of that step, what is going on}
  defp handshake_position(%{state: :connecting}),
    do: {:connect, :current, "Opening the TCP connection."}

  defp handshake_position(%{state: :connected} = node) do
    if node[:idn],
      do: {:describe, :current, "Waiting for the node's description."},
      else: {:identify, :current, "Waiting for the node to identify itself (*IDN?)."}
  end

  defp handshake_position(%{state: :could_not_initialize} = node) do
    error = handshake_error_text(node)

    cond do
      error ->
        {:describe, :failed,
         "The node answered the describe request with an error: #{error}. It is asked again."}

      node[:idn] ->
        {:describe, :failed, "The node did not answer the describe request. It is asked again."}

      true ->
        {:identify, :failed,
         "The node did not identify itself (no answer to *IDN?). It is asked again."}
    end
  end

  defp handshake_position(%{state: :initialized}),
    do: {:record, :current, "Storing the node and starting to record."}

  defp handshake_position(_node),
    do:
      {:connect, :failed, "The node does not accept the connection. Retrying every few seconds."}

  defp step_done_detail(:connect, _node), do: "TCP connection is open."

  defp step_done_detail(:identify, node) do
    case node[:idn] do
      %{version: version} when is_binary(version) -> "Speaks SECoP #{version}."
      _ -> "The node identified itself."
    end
  end

  defp step_done_detail(:describe, node) do
    case node[:equipment_id] do
      id when is_binary(id) -> "Description of #{Util.display_name(id)} received."
      _ -> "Description received."
    end
  end

  defp step_pending_detail(:identify), do: "Ask the node which SECoP version it speaks."
  defp step_pending_detail(:describe), do: "Read the node's modules and parameters."
  defp step_pending_detail(:record), do: "Store the node and start recording."
end
