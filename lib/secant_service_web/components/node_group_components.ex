defmodule SecantServiceWeb.NodeGroupComponents do
  @moduledoc """
  The dropdown listing the nodes of a group (`SecantService.NodeGroups`), used
  by the dashboard's node list, the system tabs and the Systems page.

  What an entry does is up to the caller: the `:item` slot gets the member and
  renders the link or button around `member_label/1`, the `:action` slot what
  comes beside it.
  """
  use Phoenix.Component

  import SecantServiceWeb.Components.LocalTime
  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.SECoPComponents, only: [node_state_dot: 2]

  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "what the button does, for screen readers"
  attr :members, :list, required: true, doc: "in the order of the dropdown"
  attr :current, :string, default: nil, doc: "address of the node on screen"
  attr :class, :any, default: nil

  attr :panel_class, :any,
    default: "inset-x-0 max-sm:top-auto max-sm:mt-12",
    doc: "places the dropdown; the default suits a group in a wrapping row"

  slot :item, required: true
  slot :action
  slot :footer

  @doc """
  The button with the number of nodes, and the dropdown it opens.

  The dropdown takes the width of its nearest positioned ancestor, so it never
  reaches beyond the page: the group itself (`sm:relative`, with a width that
  fits an entry), and on phones the whole row of groups (`relative`).
  """
  def member_dropdown(assigns) do
    ~H"""
    <div id={@id} class={["dropdown static flex", @class]}>
      <div
        tabindex="0"
        role="button"
        aria-haspopup="true"
        aria-label={@label}
        title={@label}
        class="flex cursor-pointer items-center gap-1 rounded-r-lg px-2.5 text-xs text-muted tabular-nums transition-colors hover:bg-base-300 hover:text-base-content"
      >
        {length(@members)}
        <.icon name="hero-chevron-down-micro" class="size-4" />
      </div>
      <div
        tabindex="-1"
        class={[
          "dropdown-content top-full z-40 mt-2 flex max-h-[60vh] flex-col overflow-hidden sc-panel shadow-xl",
          @panel_class
        ]}
      >
        <.member_list members={@members} current={@current}>
          <:item :let={member}>{render_slot(@item, member)}</:item>
          <:action :let={member}>{render_slot(@action, member)}</:action>
        </.member_list>
        <div :if={@footer != []} class="empty:hidden">{render_slot(@footer)}</div>
      </div>
    </div>
    """
  end

  attr :members, :list, required: true
  attr :current, :string, default: nil
  slot :item, required: true
  slot :action

  @doc "The members under the headings Online and Disconnected, in the order given."
  def member_list(assigns) do
    {online, offline} = Enum.split_with(assigns.members, & &1.online?)
    sections = [{"Online", online}, {"Disconnected", offline}]
    assigns = assign(assigns, :sections, Enum.reject(sections, &(elem(&1, 1) == [])))

    ~H"""
    <div class="min-h-0 overflow-y-auto p-2" data-member-list>
      <section :for={{heading, members} <- @sections} class="not-first:mt-2">
        <h3 class="px-2 py-1 text-xs font-semibold tracking-wide text-muted uppercase">
          {heading} <span class="font-normal tabular-nums">{length(members)}</span>
        </h3>
        <ul>
          <li
            :for={member <- members}
            data-address={member.address}
            class={[
              "flex items-center gap-1 rounded transition-colors hover:bg-base-200",
              member.address == @current && "bg-base-200"
            ]}
          >
            {render_slot(@item, member)}
            {render_slot(@action, member)}
          </li>
        </ul>
      </section>
    </div>
    """
  end

  @doc "The classes of the link or button in the `:item` slot."
  def item_class, do: "flex min-w-0 flex-1 cursor-pointer rounded px-2 py-1.5 text-left"

  attr :id, :string, required: true, doc: "id of the time, unique on the page"
  attr :member, :map, required: true
  attr :current, :string, default: nil

  @doc "A node in the dropdown: its state, address and, when offline, since when."
  def member_label(assigns) do
    ~H"""
    <span class="flex min-w-0 flex-1 items-center gap-2.5">
      <.member_dot member={@member} />
      <span class="flex min-w-0 flex-1 flex-col leading-tight">
        <span class="truncate font-mono text-xs font-medium">{@member.address}</span>
        <span class="text-xs text-muted"><.member_status id={@id} member={@member} /></span>
      </span>
      <span
        :if={@member.address == @current}
        data-on-screen
        title="On screen"
        class="flex shrink-0 text-primary"
      >
        <.icon name="hero-check-micro" class="size-4" /><span class="sr-only">on screen</span>
      </span>
    </span>
    """
  end

  attr :member, :map, required: true

  def member_dot(assigns) do
    ~H"""
    <span class={["size-2 shrink-0 rounded-full", dot(@member)]}></span>
    """
  end

  attr :id, :string, required: true, doc: "id of the time, unique on the page"
  attr :member, :map, required: true

  @doc "The connection state of a node in words."
  def member_status(assigns) do
    assigns = assign(assigns, :status, status(assigns.member))

    ~H"""
    <%= if @status == :disconnected do %>
      disconnected since <.local_time id={@id} at={@member.disconnected_at} />
    <% else %>
      {@status}
    <% end %>
    """
  end

  attr :group, :map, required: true

  @doc "How many nodes of the group are online, when the one shown is not."
  def online_hint(assigns) do
    ~H"""
    <span
      :if={not @group.shown.online? and @group.online_count > 0}
      data-online-hint
      class="shrink-0 rounded-full border border-st-idle/40 px-2 py-px text-xs whitespace-nowrap text-st-idle"
    >
      {@group.online_count} online
    </span>
    """
  end

  # a client that is initialized with another session is about to restart
  # the services: neither connected nor disconnected
  defp dot(%{online?: false, state: :initialized}), do: node_state_dot(:connecting, true)
  defp dot(%{online?: true} = member), do: node_state_dot(:initialized, member[:active] != false)
  defp dot(member), do: node_state_dot(member[:state], true)

  defp status(%{online?: true, active: false}), do: "connected, live updates paused"
  defp status(%{online?: true}), do: "connected"
  # its connection is open, so when it was lost before says nothing
  defp status(%{state: :could_not_initialize}), do: "not answering"
  defp status(%{state: :connected}), do: "connecting"
  defp status(%{disconnected_at: %DateTime{}}), do: :disconnected
  defp status(%{state: :disconnected}), do: "never connected"
  defp status(%{state: state}) when state != nil, do: "connecting"
  defp status(_member), do: "not connected"
end
