defmodule SecantServiceWeb.DashboardComponents.CloseNodes do
  @moduledoc """
  Asks before nodes are closed (`SecantService.NodeManager.close_nodes/1`):
  the button for the node on screen and the confirmation dialog.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS
  alias SecantService.NodeGroups
  alias SecantService.NodeManager
  alias SecantService.Topics

  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.NodeGroupComponents, only: [member_label: 1, member_status: 1]

  @doc """
  What the dialog asks about, for those of `members` that can be closed; nil
  if there are none. The nodes are fixed here: one that disconnects while the
  dialog is open is not added.
  """
  def close_request(members, hidden_groups) do
    case Enum.filter(members, &NodeManager.closable?/1) do
      [] ->
        nil

      members ->
        members
        |> Enum.map(&Map.put(&1, :hidden?, MapSet.member?(hidden_groups, NodeGroups.key(&1))))
        |> groups()
        |> request(length(members))
    end
  end

  @doc """
  The request without the nodes `node_ids`, which were closed or are to be
  kept; nil if none is left to ask about. The groups keep their order, so no
  row moves while the user closes one node after the other.
  """
  def drop_from_request(nil, _node_ids), do: nil

  def drop_from_request(%{groups: groups, asked: asked}, node_ids) do
    groups =
      for group <- groups,
          members = Enum.reject(group.members, &(&1.node_id in node_ids)),
          members != [],
          do: %{group | members: members}

    if groups == [], do: nil, else: request(groups, asked)
  end

  # `asked` is the number of nodes when the dialog opened
  defp request(groups, asked) do
    members = Enum.flat_map(groups, & &1.members)

    %{
      asked: asked,
      members: members,
      groups: groups,
      hidden: Enum.count(members, & &1.hidden?)
    }
  end

  # the nodes per equipment id, most first, those without one together and last
  defp groups(members) do
    members
    |> Enum.group_by(fn member ->
      case NodeGroups.key(member) do
        {:equipment, id} -> id
        {:node, _address} -> nil
      end
    end)
    |> Enum.map(fn {id, [member | _] = members} ->
      %{
        id: if(id, do: NodeGroups.dom_id({:equipment, id}), else: "unidentified"),
        equipment_id: id,
        name: if(id, do: NodeGroups.display_name(member), else: "Not identified yet"),
        members: NodeGroups.sort_members(members)
      }
    end)
    |> Enum.sort_by(&{&1.equipment_id == nil, -length(&1.members), &1.name})
  end

  @doc "The message once nodes were closed, as `NodeManager.close_nodes/1` reports it."
  def result_message(%{closed: closed, kept: kept}) do
    closed_text =
      case closed do
        [] -> "No node was closed."
        [node_id] -> "Closed #{Topics.node_address(node_id)}."
        _ -> "Closed #{length(closed)} nodes."
      end

    if kept == [], do: closed_text, else: closed_text <> " " <> kept_text(kept)
  end

  @named 5

  defp kept_text(kept) do
    {named, rest} = kept |> Enum.sort() |> Enum.map(&Topics.node_address/1) |> Enum.split(@named)
    more = if rest == [], do: "", else: " and #{length(rest)} more"
    "Kept open, no longer disconnected: #{Enum.join(named, ", ")}#{more}."
  end

  attr :node, :map, default: nil, doc: "the client's state of the node on screen"

  @doc "Closes the node on screen; not shown while it cannot be closed."
  def close_button(assigns) do
    ~H"""
    <button
      :if={NodeManager.closable?(@node)}
      type="button"
      id="close-node-btn"
      phx-click="ask_close"
      phx-value-node={@node.pubsub_topic}
      class="btn btn-sm border-line bg-transparent font-normal"
      title="Stop trying to reconnect to this node and remove it from the list"
    >
      <.icon name="hero-x-mark-micro" class="size-4" /> Close node
    </button>
    """
  end

  defp hidden_text(true, _hidden), do: "It is hidden in the node list."
  defp hidden_text(false, 1), do: "1 of these is hidden in the node list."
  defp hidden_text(false, hidden), do: "#{hidden} of these are hidden in the node list."

  attr :request, :map, default: nil, doc: "`close_request/2`, nil while nothing is asked"

  def close_dialog(assigns) do
    assigns =
      assign(assigns,
        retention_days: Application.get_env(:secant_service, :data_retention_days, 30),
        count: if(assigns.request, do: length(assigns.request.members), else: 0),
        single?: match?(%{asked: 1}, assigns.request)
      )

    ~H"""
    <.modal
      id="close-nodes-modal"
      title={title(@single?, @count)}
      show={@request != nil}
      on_cancel={JS.push("cancel_close")}
    >
      <div :if={@request} id="close-nodes-request" class="flex flex-col gap-4 text-sm">
        <div :if={@single?} id="close-nodes-name">
          <% [%{members: [member]} = group] = @request.groups %>
          <p class="flex flex-wrap items-baseline gap-x-2">
            <strong :if={group.equipment_id}>{group.name}</strong>
            <span class="font-mono">{member.address}</span>
          </p>
          <p class="text-xs text-muted">
            <.member_status id={"close-nodes-time-#{member.address}"} member={member} />
          </p>
        </div>
        <ul
          :if={not @single?}
          id="close-nodes-counts"
          class="max-h-[45vh] divide-y divide-line overflow-y-auto rounded-box border border-line"
        >
          <li :for={group <- @request.groups} data-equipment-id={group.equipment_id}>
            <%!-- expanded in the browser; kept when the page is patched --%>
            <details
              id={"close-nodes-group-#{group.id}"}
              class="group/nodes"
              phx-mounted={JS.ignore_attributes(["open"])}
            >
              <summary
                class="flex cursor-pointer list-none items-center gap-2 px-3 py-1.5 transition-colors hover:bg-base-200 [&::-webkit-details-marker]:hidden"
                title="Show the addresses and when they disconnected"
              >
                <.icon
                  name="hero-chevron-right-micro"
                  class="size-4 shrink-0 text-muted transition-transform group-open/nodes:rotate-90"
                />
                <span class="min-w-0 flex-1 truncate">{group.name}</span>
                <span class="tabular-nums">{length(group.members)}</span>
              </summary>
              <ul class="flex flex-col gap-2 pt-1 pr-3 pb-3 pl-9">
                <li
                  :for={member <- group.members}
                  data-address={member.address}
                  class="flex items-center gap-2"
                >
                  <.member_label id={"close-nodes-time-#{member.address}"} member={member} />
                  <button
                    type="button"
                    id={"close-nodes-one-" <> member.address}
                    phx-click="close_one"
                    phx-value-node={member.address}
                    class="flex shrink-0 cursor-pointer rounded p-1.5 text-muted transition-colors hover:bg-base-300 hover:text-st-error"
                    title="Close only this node now"
                    aria-label={"Close only #{member.address} now"}
                  >
                    <.icon name="hero-x-mark-micro" class="size-4" />
                  </button>
                </li>
              </ul>
            </details>
          </li>
        </ul>
        <p :if={@request.hidden > 0} id="close-nodes-hidden">
          {hidden_text(@count == 1, @request.hidden)}
        </p>
        <ul class="flex list-disc flex-col gap-1 pl-5 text-muted">
          <li>
            The service stops trying to reconnect, and {if(@count == 1,
              do: "the node leaves",
              else: "the nodes leave"
            )} the list for every viewer.
          </li>
          <li id="close-nodes-retention">
            Recordings are kept. They move to the trash after {@retention_days} days, unless marked as favourites.
          </li>
          <li>A node that is found again starts a new recording.</li>
        </ul>
        <div class="flex justify-end gap-2">
          <button
            type="button"
            id="close-nodes-cancel"
            phx-click="cancel_close"
            class="btn btn-sm btn-ghost"
          >
            {if(@count < @request.asked, do: "Done", else: "Cancel")}
          </button>
          <button
            type="button"
            id="close-nodes-confirm"
            phx-click="confirm_close"
            class="btn btn-sm btn-error"
          >
            {if(@count == 1, do: "Close node", else: "Close #{@count} nodes")}
          </button>
        </div>
      </div>
    </.modal>
    """
  end

  defp title(true, _count), do: "Close this node?"
  defp title(false, 1), do: "Close 1 disconnected node?"
  defp title(false, count), do: "Close #{count} disconnected nodes?"
end
