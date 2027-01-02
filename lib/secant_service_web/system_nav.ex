defmodule SecantServiceWeb.SystemNav do
  @moduledoc """
  Navigation between the live views of SECoP systems: the rows of the Systems page
  (`rows/3`), the systems that can be opened (`node_entries/5`), and the tabs of the
  live view (`tabs/2`).
  """
  use SecantServiceWeb, :verified_routes

  alias SecantService.NodeGroups
  alias SecantService.Systems
  alias SecantService.Util
  alias SecantServiceWeb.DistributedSystems

  @doc """
  The systems of `node` in the order of the Systems page, each subsystem after
  its container. `ancestors` are the systems containing it, outermost first;
  `view?` says whether `views` (`%{local_name => match}`) has a view for it, and
  `drawing` is what `SecantServiceWeb.Systems.thumbnail/1` takes, or nil.

  A subsystem reached a second time (shared, or a cycle) is listed only where
  first reached. The systems in `parts`, the node's parts of distributed
  systems, come last, so that what they share with a system of the node's own
  is listed there.
  """
  def rows(node, views, parts \\ []) do
    node
    |> Systems.tree(parts)
    |> flatten([])
    |> Enum.map(fn row ->
      Map.merge(row, %{
        view?: is_map_key(views, row.local_name),
        drawing: drawing(views[row.local_name])
      })
    end)
  end

  defp drawing(%{definition: definition, version: version}), do: {definition, version}
  defp drawing(_view), do: nil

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

  @doc """
  The entries of the node at `address`: one per top-level system that has a
  view or a subsystem with one, as

      %{key:, address:, equipment_id:, local_name:, target:, online?:,
        disconnected_at:, state:, module_count:, drawing:,
        members: [%{key:, local_name:, depth:, view?:}]}

  `target` is the system that opens: itself when it has a view, else its first
  subsystem with one. `members` are the system and its subsystems, in row
  order, that have a view or contain one that has. `module_count` counts the
  distinct modules bound at any depth. `connection` is from `connection/2`, and
  `parts` as for `rows/3`.
  """
  def node_entries(address, node, views, connection, parts \\ []) do
    rows = rows(node, views, parts)
    needed = needed(rows)

    module_names =
      for %{name: name} <- node.modules || [], is_binary(name), into: MapSet.new(), do: name

    by_name = Map.new(Systems.entries(node), &{&1.local_name, &1})

    for %{ancestors: []} = root <- rows,
        members =
          for(
            row <- rows,
            row.local_name == root.local_name or List.first(row.ancestors) == root.local_name,
            MapSet.member?(needed, row.local_name),
            do: %{
              key: key(address, row.local_name),
              local_name: row.local_name,
              depth: length(row.ancestors),
              view?: row.view?
            }
          ),
        target = Enum.find_value(members, &(&1.view? && &1.local_name)) do
      Map.merge(connection, %{
        key: key(address, root.local_name),
        address: address,
        equipment_id: node.equipment_id,
        local_name: root.local_name,
        target: target,
        module_count: module_count(root.local_name, by_name, module_names),
        drawing: root.drawing || Enum.find_value(rows, &(&1.local_name == target && &1.drawing)),
        members: members
      })
    end
  end

  defp needed(rows) do
    for %{view?: true} = row <- rows,
        name <- [row.local_name | row.ancestors],
        into: MapSet.new(),
        do: name
  end

  defp module_count(local_name, by_name, module_names) do
    {modules, _seen} = reach(local_name, by_name, module_names, {MapSet.new(), MapSet.new()})
    MapSet.size(modules)
  end

  defp reach(local_name, by_name, module_names, {modules, seen} = acc) do
    case by_name do
      %{^local_name => entry} ->
        if MapSet.member?(seen, local_name) do
          acc
        else
          Enum.reduce(entry.roles, {modules, MapSet.put(seen, local_name)}, fn
            {_role, value}, {modules, seen} = acc ->
              # a module name wins over a local system name, as in bindings
              if MapSet.member?(module_names, value),
                do: {MapSet.put(modules, value), seen},
                else: reach(value, by_name, module_names, acc)
          end)
        end

      _ ->
        acc
    end
  end

  @doc """
  The tabs for the entries of all nodes, with the node at `address` on screen:
  the groups of `SecantService.NodeGroups.group/3` by equipment id (or address
  without one) and local name. A tab shows its `shown` entry and opens its
  `primary` one. Each distributed system has a tab of its own.

  The system with most modules comes first, then by equipment id or address,
  then by local name.
  """
  def tabs(entries, address) do
    entries
    |> NodeGroups.group(address, &{group_key(&1), &1.local_name})
    |> Enum.sort_by(fn %{key: {{_kind, name}, local_name}, shown: entry} ->
      {-entry.module_count, name, Systems.natural_key(local_name)}
    end)
  end

  @doc """
  The tabs of `tabs/2` in the groups of the rail, one per equipment id, in the
  order of each group's first tab: `%{key:, heading:, address:, tabs:}`.
  `address` is nil when the group's nodes differ or the heading is the address.
  A distributed system is a group of its own, without a heading.
  """
  def groups(tabs) do
    by_key = Enum.group_by(tabs, &rail_key/1)

    for key <- tabs |> Enum.map(&rail_key/1) |> Enum.uniq() do
      tabs = by_key[key]
      Map.merge(%{key: key, tabs: tabs}, heading(key, tabs))
    end
  end

  defp rail_key(%{key: {node, _local_name} = key}) do
    if node == {:node, DistributedSystems.address()}, do: {:distributed, key}, else: node
  end

  defp heading({:equipment, id}, tabs) do
    case Enum.uniq_by(tabs, & &1.shown.address) do
      [tab] -> %{heading: Util.display_name(id), address: tab.shown.address}
      _ -> %{heading: Util.display_name(id), address: nil}
    end
  end

  defp heading({:node, address}, _tabs), do: %{heading: address, address: nil}
  defp heading({:distributed, _key}, _tabs), do: %{heading: nil, address: nil}

  @doc """
  A few letters for a system without a drawing (`"potentiostat_channel1"` →
  `"pc1"`, `"hotel1"` → `"hot1"`). Not unique.
  """
  def short_name(local_name) do
    case String.split(local_name, ~r/[^\p{L}\p{N}]+/u, trim: true) do
      [] -> String.slice(local_name, 0, 3)
      [word] -> shorten(word, 3)
      words -> words |> Enum.map_join(&shorten(&1, 1)) |> String.slice(0, 5)
    end
  end

  @doc """
  What tells tabs with the same drawing apart, by the key of the shown entry: the
  number at the end of the name, else its short name.
  """
  def marks(tabs) do
    alike = Enum.frequencies_by(tabs, & &1.shown[:drawing])

    for %{shown: %{drawing: drawing} = entry} <- tabs,
        alike[drawing] > 1 and SecantServiceWeb.Systems.thumbnail(drawing) != nil,
        into: %{} do
      case Regex.run(~r/\d{1,3}$/, entry.local_name) do
        [number] -> {entry.key, number}
        nil -> {entry.key, short_name(entry.local_name)}
      end
    end
  end

  defp shorten(word, letters) do
    [_, name, number] = Regex.run(~r/^(.*?)(\p{N}*)$/u, word)
    String.slice(name, 0, letters) <> String.slice(number, 0, 3)
  end

  # the equipment id of a distributed system's entry is the number of its nodes
  defp group_key(entry) do
    if entry.address == DistributedSystems.address(),
      do: {:node, entry.address},
      else: NodeGroups.key(entry)
  end

  @doc "The entry whose members include the system `local_name` of the node at `address`, or nil."
  def current(entries, address, local_name) do
    Enum.find(entries, fn entry ->
      entry.address == address and Enum.any?(entry.members, &(&1.local_name == local_name))
    end)
  end

  @doc """
  The connection of a node from its client state, nil when the client does not have
  it. It is online only when the client is initialized with the session `uuid`.
  """
  def connection(nil, _uuid), do: %{online?: false, disconnected_at: nil, state: nil}

  def connection(client_state, uuid) do
    state = Map.get(client_state, :state)

    %{
      online?: state == :initialized and Map.get(client_state, :uuid) == uuid,
      disconnected_at: Map.get(client_state, :disconnected_at),
      state: state
    }
  end

  def put_connection(entries, connection), do: Enum.map(entries, &Map.merge(&1, connection))

  @doc """
  The live view of a system; for `SecantServiceWeb.DistributedSystems.address/0`,
  `local_name` is the path of a distributed one.
  """
  def view_path(address, local_name, query \\ []) do
    if address == DistributedSystems.address(),
      do: ~p"/distributed/#{local_name}?#{query}",
      else: ~p"/systems/#{address}/#{local_name}?#{query}"
  end

  def history_path(path, query \\ []), do: ~p"/distributed/#{path}/history?#{query}"

  def key(address, local_name), do: address <> "/" <> local_name
end
