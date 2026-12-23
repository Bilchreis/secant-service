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
        %{
          node_ids: Enum.map(members, & &1.node_id),
          names: members |> Enum.map(&{NodeGroups.display_name(&1), &1.address}) |> Enum.sort(),
          counts: counts(members),
          hidden: Enum.count(members, &MapSet.member?(hidden_groups, NodeGroups.key(&1)))
        }
    end
  end

  # number of nodes per equipment id, most first, those without one last
  defp counts(members) do
    members
    |> Enum.group_by(fn member ->
      case NodeGroups.key(member) do
        {:equipment, id} -> id
        {:node, _address} -> nil
      end
    end)
    |> Enum.map(fn {id, [member | _] = members} ->
      %{
        equipment_id: id,
        name: if(id, do: NodeGroups.display_name(member), else: "Not identified yet"),
        count: length(members)
      }
    end)
    |> Enum.sort_by(&{&1.equipment_id == nil, -&1.count, &1.name})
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

  attr :request, :map, default: nil, doc: "`close_request/2`, nil while nothing is asked"

  def close_dialog(assigns) do
    assigns =
      assign(assigns,
        retention_days: Application.get_env(:secant_service, :data_retention_days, 30),
        count: if(assigns.request, do: length(assigns.request.node_ids), else: 0)
      )

    ~H"""
    <.modal
      id="close-nodes-modal"
      title={if(@count == 1, do: "Close this node?", else: "Close #{@count} disconnected nodes?")}
      show={@request != nil}
      on_cancel={JS.push("cancel_close")}
    >
      <div :if={@request} id="close-nodes-request" class="flex flex-col gap-4 text-sm">
        <p :if={@count == 1} id="close-nodes-name" class="flex flex-wrap items-baseline gap-x-2">
          <% [{name, address}] = @request.names %>
          <strong :if={name != address}>{name}</strong>
          <span class="font-mono">{address}</span>
        </p>
        <ul
          :if={@count > 1}
          id="close-nodes-counts"
          class="max-h-[30vh] divide-y divide-line overflow-y-auto rounded-box border border-line"
        >
          <li
            :for={group <- @request.counts}
            data-equipment-id={group.equipment_id}
            class="flex justify-between gap-4 px-3 py-1.5"
          >
            <span class="min-w-0 truncate">{group.name}</span>
            <span class="tabular-nums">{group.count}</span>
          </li>
        </ul>
        <p :if={@request.hidden > 0} id="close-nodes-hidden">
          {@request.hidden} of these {if(@request.hidden == 1, do: "is", else: "are")} hidden in the node list.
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
            Cancel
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
end
