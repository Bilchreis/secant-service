defmodule SecantServiceWeb.PulseLive do
  @moduledoc """
  The pulse of all equipment, on every page: whether every node the service
  knows is connected and recording, in a few words, and which ones are not.

  The root layout renders it beside the page, so it stays as it is while pages
  change. It reads the connection states only, never values, and only after a
  change (`state_change` and the like), at most every 300 ms.
  """
  use SecantServiceWeb, :live_view

  alias SecantService.Model
  alias SecantService.NodeGroups
  alias SecantService.NodeSupervisor
  alias SecantService.RecordingLock
  alias SecantService.Topics
  alias SecantServiceWeb.RecordingStatus

  @refresh_after_ms Application.compile_env(:secant_service, :pulse_refresh_after, 300)
  @ask_again_after_ms Application.compile_env(:secant_service, :pulse_ask_again_after, 1_000)
  @listed 4

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      for topic <- ~w(state_change secop_conn_state new_node descriptive_data_change),
          do: Phoenix.PubSub.subscribe(:secant_client_pubsub, topic)

      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.node_services())
      Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.recording_status())
    end

    # nodes that do not answer hold up nothing but this
    {:ok, assign(socket, pulse: nil, known: %{}, refresh: connected?(socket) && refresh_in(0)),
     layout: false}
  end

  @impl true
  def handle_info(:refresh, socket) do
    {states, silent} = Model.node_states()
    states = Map.new(states, fn {node_id, state} -> {node_id, recorded(state)} end)
    known = Map.merge(socket.assigns.known, states)

    # a node that does not answer is there, but nothing says that it is fine
    waiting = Map.new(silent, &{&1, Map.put(known[&1] || unknown(&1), :state, :connecting)})
    states = Map.merge(states, waiting)

    # nothing announces that it answers again
    refresh = if silent != [], do: refresh_in(@ask_again_after_ms)

    pulse =
      case RecordingLock.status() do
        :recording -> pulse(Map.values(states))
        waiting -> waiting(waiting)
      end

    {:noreply, assign(socket, pulse: pulse, known: states, refresh: refresh)}
  end

  # any other message says that something changed
  def handle_info(_change, %{assigns: %{refresh: nil}} = socket),
    do: {:noreply, assign(socket, :refresh, refresh_in(@refresh_after_ms))}

  def handle_info(_change, socket), do: {:noreply, socket}

  # a connected node is recorded by the services of its session, which can still
  # be starting or have gone down; `Topics.node_services/0` says when they are there
  defp recorded(%{state: :initialized, active: true} = node) do
    if NodeSupervisor.running_uuid(node.node_id) == node.uuid,
      do: node,
      else: %{node | state: :connecting}
  end

  defp recorded(node), do: node

  defp unknown(node_id) do
    %{
      node_id: node_id,
      pubsub_topic: Topics.node_address(node_id),
      equipment_id: nil,
      state: :connecting,
      active: true,
      disconnected_at: nil
    }
  end

  defp refresh_in(ms), do: Process.send_after(self(), :refresh, ms)

  @doc """
  What to say of the nodes with these client states:
  `%{level:, title:, text:, nodes:}`, with the nodes that need a look. Of
  several nodes with the same equipment id it is enough that one is recorded:
  the others are earlier addresses of the same equipment.
  """
  @spec pulse([map()]) :: map()
  def pulse(states) do
    shown =
      states
      |> Map.new(&{&1.node_id, &1})
      |> NodeGroups.from_nodes()
      |> NodeGroups.group(nil)
      |> Enum.map(&(Enum.find(&1.members, fn node -> recording?(node) end) || &1.shown))
      |> Enum.sort_by(&NodeGroups.sort_name/1)

    away = Enum.filter(shown, &(&1.state in [:disconnected, :could_not_initialize]))
    paused = Enum.filter(shown, &(&1.state == :initialized and &1.active == false))
    joining = Enum.filter(shown, &(&1.state in [:connecting, :connected]))

    cond do
      shown == [] ->
        %{level: :none, title: "No equipment", text: "Nothing connected yet", nodes: []}

      away != [] ->
        %{
          level: :away,
          title: "#{length(away)} offline",
          text: "of #{length(shown)}",
          nodes: away
        }

      paused != [] ->
        %{level: :paused, title: "#{length(paused)} paused", text: "not recording", nodes: paused}

      joining != [] ->
        %{
          level: :joining,
          title: "Connecting",
          text: "#{length(joining)} of #{length(shown)}",
          nodes: joining
        }

      true ->
        %{level: :steady, title: "All steady", text: "#{length(shown)} recording", nodes: []}
    end
  end

  # this copy of the service does not record, and so has no nodes
  defp waiting(status) do
    %{level: :waiting, title: "Not recording", text: RecordingStatus.short(status), nodes: []}
  end

  defp recording?(node), do: node.state == :initialized and node.active != false

  @impl true
  def render(assigns) do
    assigns = assign(assigns, listed: @listed)

    ~H"""
    <div id="pulse" class="group relative" data-level={@pulse && @pulse.level}>
      <.link
        :if={@pulse}
        href={~p"/dashboard?#{address(@pulse.nodes)}"}
        class="flex items-center gap-2 rounded-xl bg-spine px-2.5 py-1.5 text-spine-content shadow-lg md:w-full md:flex-col md:gap-1.5 md:bg-white/8 md:px-1 md:py-2 md:text-center md:shadow-none"
      >
        <span class={["sc-pulse-dot size-2.5 shrink-0 rounded-full", dot(@pulse.level)]}></span>
        <span class="sr-only">All equipment:</span>
        <%!-- around both, so that the change from one to the other is announced --%>
        <span role="status" class="text-xs leading-tight">
          <span class="sc-pulse-text flex flex-col">
            <span class="font-semibold">{@pulse.title}</span>
            <span class="text-[11px] text-spine-muted">{@pulse.text}</span>
          </span>
          <%!-- instead of the last state, while the page has lost the service --%>
          <span class="sc-pulse-lost hidden font-semibold">Not connected</span>
        </span>
      </.link>
      <div
        :if={@pulse && @pulse.nodes != []}
        class="sc-pulse-nodes invisible absolute right-0 bottom-full z-50 w-64 pb-2 opacity-0 transition-opacity group-focus-within:visible group-focus-within:opacity-100 group-hover:visible group-hover:opacity-100 md:right-auto md:bottom-0 md:left-full md:pb-0 md:pl-3"
      >
        <ul class="sc-panel p-2 text-sm text-base-content">
          <li :for={node <- Enum.take(@pulse.nodes, @listed)}>
            <.link
              href={~p"/dashboard?#{address([node])}"}
              class="flex items-center gap-2 rounded-lg px-2 py-1.5 hover:bg-base-200"
            >
              <span class={["size-2 shrink-0 rounded-full", dot(@pulse.level)]}></span>
              <span class="min-w-0 flex-1 truncate font-medium">{NodeGroups.display_name(node)}</span>
              <span class="text-xs text-muted">{word(@pulse.level)}</span>
            </.link>
          </li>
          <li :if={length(@pulse.nodes) > @listed} class="px-2 py-1 text-xs text-muted">
            and {length(@pulse.nodes) - @listed} more
          </li>
        </ul>
      </div>
    </div>
    """
  end

  defp address([node | _]), do: [node: Topics.node_address(node.node_id)]
  defp address([]), do: []

  defp dot(:steady), do: "bg-[#3ecf8e] text-[#3ecf8e] sc-beat"
  defp dot(:away), do: "bg-[#ff7a88]"
  defp dot(level) when level in [:paused, :joining, :waiting], do: "bg-[#f3c04b]"
  defp dot(_none), do: "bg-spine-muted"

  defp word(:away), do: "offline"
  defp word(:paused), do: "paused"
  defp word(_joining), do: "connecting"
end
