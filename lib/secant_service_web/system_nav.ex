defmodule SecantServiceWeb.SystemNav do
  @moduledoc """
  Navigation between the live views of SECoP systems, built from node
  descriptions and their view matches (`SecantServiceWeb.Systems.views/1`).

  `rows/2` is the Systems page's list of a node's systems; `node_entries/4`
  turns it into one entry per top-level system that can be opened in a view,
  each with the members of its subsystem menu. `tabs/2` groups the entries of
  all nodes into the tabs of the live view: one per equipment id and local
  name (`SecantService.NodeGroups`), so the same system on several nodes of
  one equipment id shares a tab. Everything here is pure.
  """
  use SecantServiceWeb, :verified_routes

  alias SecantService.NodeGroups
  alias SecantService.Systems
  alias SecantService.Util
  alias SecantServiceWeb.DistributedSystems

  @doc """
  The systems of `node` in the order of the Systems page: each subsystem after
  its container, with the local names of the systems containing it
  (`ancestors`, outermost first), its number of subsystems, whether
  `views` (`%{local_name => match}`) has a view for it, and what draws it
  (`SecantServiceWeb.Systems.thumbnail/1`). A subsystem reached a
  second time (shared, or a cycle) is listed once, where first reached. The
  top-level systems named in `parts`, a node's parts of distributed systems,
  come last, so what they share with a system of the node's own is listed
  there.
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

  # where the drawing that stands for a system is from: the definition of its view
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

  `target` is the system the tab opens: itself when it has a view, else its
  first subsystem with one. `members` are the system and its subsystems in
  row order, keeping those with a view or with a subsystem that has one.
  `drawing` is what draws the system, or else its target.
  `module_count` counts the distinct modules bound by the system and its
  subsystems at any depth. `connection` is the node's `connection/2`, and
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

  # the systems with a view and every system containing one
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
  groups as from `SecantService.NodeGroups.group/3`, keyed by equipment id (or
  node) and local name. A tab stands for its `shown` entry and opens its
  `primary` one. Distributed systems are no node's, and are not grouped.

  The shown entry with most modules comes first, then by equipment id (or
  address without one), then by local name in natural order. None of these
  changes when a node moves to another port.
  """
  def tabs(entries, address) do
    entries
    |> NodeGroups.group(address, &{group_key(&1), &1.local_name})
    |> Enum.sort_by(fn %{key: {{_kind, name}, local_name}, shown: entry} ->
      {-entry.module_count, name, Systems.natural_key(local_name)}
    end)
  end

  @doc """
  The tabs of `tabs/2` in the groups of the rail, in the order of each group's
  first tab: `%{key:, heading:, address:, tabs:}`. The systems of one equipment
  id are a group, whose `address` is that of its nodes shown, or nil when they
  differ. A node without an equipment id is headed by its address. A
  distributed system is a group of its own, without a heading.
  """
  def groups(tabs) do
    by_key = Enum.group_by(tabs, &rail_key/1)

    for key <- tabs |> Enum.map(&rail_key/1) |> Enum.uniq() do
      tabs = by_key[key]
      Map.merge(%{key: key, tabs: tabs}, heading(key, tabs))
    end
  end

  # all distributed systems share the first part of their keys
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
  A few letters for a system without a drawing: the first of each word and
  the numbers after them (`"potentiostat_channel1"` → `"pc1"`), of a single
  word the first three (`"hotel1"` → `"hot1"`). Two systems can have the same.
  """
  def short_name(local_name) do
    case String.split(local_name, ~r/[^\p{L}\p{N}]+/u, trim: true) do
      [] -> String.slice(local_name, 0, 3)
      [word] -> shorten(word, 3)
      words -> words |> Enum.map_join(&shorten(&1, 1)) |> String.slice(0, 5)
    end
  end

  @doc """
  What tells the tabs apart whose systems have the same drawing: the number at
  the end of the name, or else its short name, by the key of the shown entry.
  Tabs without a like have none, nor those that show letters.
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
  The connection of a node with running services of session `uuid`, from its
  client state (nil when the client does not have the node): whether it is online,
  which takes the client to be initialized with that session, when the
  connection was lost, and the client's state.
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

  @doc "Sets the node's `connection/2` on its entries."
  def put_connection(entries, connection), do: Enum.map(entries, &Map.merge(&1, connection))

  @doc """
  The page of the live view of the system `local_name` of the node at
  `address`, or of the distributed system at that path for
  `SecantServiceWeb.DistributedSystems.address/0`, with `query` (`page`). The
  one place that knows.
  """
  def view_path(address, local_name, query \\ []) do
    if address == DistributedSystems.address(),
      do: ~p"/distributed/#{local_name}?#{query}",
      else: ~p"/systems/#{address}/#{local_name}?#{query}"
  end

  @doc """
  The page of the history of the distributed system at `path`, with `query`
  (`at`, `from`, `to`, `page`).
  """
  def history_path(path, query \\ []), do: ~p"/distributed/#{path}/history?#{query}"

  @doc "The key of a system, unique across nodes: `address/local_name`."
  def key(address, local_name), do: address <> "/" <> local_name
end
