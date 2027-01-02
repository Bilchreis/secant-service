defmodule SecantService.NodeGroups do
  @moduledoc """
  Groups nodes that share an equipment id.

  Members are listed online first, in address order, then offline, the last to
  disconnect first, and those that were never connected at the end. The first is the
  group's primary node, unless the node on screen is an online member: then it is
  that one.
  """
  alias SecantService.Topics
  alias SecantService.Util

  @typedoc "What tells whose a node is; a `t:member/0` is one."
  @type identity :: %{
          required(:address) => String.t(),
          required(:equipment_id) => String.t() | nil,
          optional(atom()) => term()
        }

  @typedoc """
  A node. `:online?` is also true while it is paused. `:disconnected_at` is nil if
  its connection was not lost, or there never was one.
  """
  @type member :: %{
          :address => String.t(),
          :equipment_id => String.t() | nil,
          :online? => boolean(),
          :disconnected_at => DateTime.t() | nil,
          optional(any()) => any()
        }

  @type t :: %{
          key: term(),
          members: [member(), ...],
          primary: member(),
          shown: member(),
          online_count: non_neg_integer()
        }

  @doc """
  The groups of `members` by `key_fun`, in no particular order. `shown` is the member
  at `current` (the address on screen), or the primary one if that is not in the group.
  """
  @spec group([member()], String.t() | nil, (member() -> term())) :: [t()]
  def group(members, current, key_fun \\ &key/1) do
    for {key, members} <- Enum.group_by(members, key_fun) do
      members = sort_members(members)
      primary = primary(members, current)

      %{
        key: key,
        members: members,
        primary: primary,
        shown: Enum.find(members, primary, &(&1.address == current)),
        online_count: Enum.count(members, & &1.online?)
      }
    end
  end

  @doc "What a node is grouped by: its equipment id, or itself without one."
  @spec key(identity()) :: {:equipment, String.t()} | {:node, String.t()}
  def key(%{equipment_id: id}) when is_binary(id) and id != "", do: {:equipment, id}
  def key(%{address: address}), do: {:node, address}

  @doc "What a node is remembered by: its equipment id, or its address without one."
  @spec name(String.t() | nil, String.t()) :: String.t()
  def name(equipment_id, address) when equipment_id in [nil, ""], do: address
  def name(equipment_id, _address), do: equipment_id

  @doc "What groups are ordered by: the `name/2` of the member."
  @spec sort_name(identity()) :: String.t()
  def sort_name(member), do: name(member.equipment_id, member.address)

  @doc "What a node is called: its equipment id as a display name, or its address."
  @spec display_name(identity()) :: String.t()
  def display_name(member) do
    case key(member) do
      {:equipment, id} -> Util.display_name(id)
      {:node, address} -> address
    end
  end

  @spec sort_members([member()]) :: [member()]
  def sort_members(members), do: Enum.sort_by(members, &rank/1)

  @spec primary([member(), ...], String.t() | nil) :: member()
  def primary(members, current) do
    Enum.find(members, &(&1.online? and &1.address == current)) ||
      members |> sort_members() |> hd()
  end

  @doc "Members from `SecantService.Model.node_summary/1` maps."
  @spec from_nodes(%{optional(term()) => map()}) :: [member()]
  def from_nodes(nodes) do
    for {_node_id, node} <- nodes do
      Map.merge(node, %{
        address: node.pubsub_topic,
        equipment_id: node[:equipment_id],
        online?: node[:state] == :initialized,
        disconnected_at: node[:disconnected_at]
      })
    end
  end

  @doc "A DOM id part for a group's key, which also names the group in events."
  @spec dom_id(term()) :: String.t()
  def dom_id({{kind, value}, name}), do: encode([to_string(kind), 0, value, 0, name])
  def dom_id({kind, value}), do: encode([to_string(kind), 0, value])

  defp encode(parts), do: parts |> IO.iodata_to_binary() |> Base.encode16(case: :lower)

  defp rank(%{online?: true} = member), do: {0, 0, address(member)}

  defp rank(%{disconnected_at: %DateTime{} = at} = member),
    do: {1, -DateTime.to_unix(at, :microsecond), address(member)}

  defp rank(member), do: {2, 0, address(member)}

  # a tuple, so that ports are compared as numbers
  defp address(%{address: address}) do
    case Topics.parse_node_address(address) do
      {:ok, {host, port}} -> {to_string(host), port}
      :error -> {address, 0}
    end
  end
end
