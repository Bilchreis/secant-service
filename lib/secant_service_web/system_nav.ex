defmodule SecantServiceWeb.SystemNav do
  @moduledoc """
  Navigation between the live views of SECoP systems, built from node
  descriptions and their view matches (`SecantServiceWeb.Systems.views/1`).

  `rows/2` is the Systems page's list of a node's systems; `node_entries/4`
  turns it into one entry per top-level system that can be opened in a view:
  the tabs of the live view, each with the members of its subsystem menu.
  Everything here is pure.
  """
  use SecantServiceWeb, :verified_routes

  alias SecantService.Systems
  alias SecantServiceWeb.DistributedSystems

  @doc """
  The systems of `node` in the order of the Systems page: each subsystem after
  its container, with the local names of the systems containing it
  (`ancestors`, outermost first), its number of subsystems and whether
  `views` (`%{local_name => match}`) has a view for it. A subsystem reached a
  second time (shared, or a cycle) is listed once, where first reached. The
  top-level systems named in `parts`, a node's parts of distributed systems,
  come last, so what they share with a system of the node's own is listed
  there.
  """
  def rows(node, views, parts \\ []) do
    node
    |> Systems.tree(parts)
    |> flatten([])
    |> Enum.map(&Map.put(&1, :view?, is_map_key(views, &1.local_name)))
  end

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

      %{key:, address:, equipment_id:, local_name:, target:, connected?:,
        module_count:, members: [%{key:, local_name:, depth:, view?:}]}

  `target` is the system the tab opens: itself when it has a view, else its
  first subsystem with one. `members` are the system and its subsystems in
  row order, keeping those with a view or with a subsystem that has one.
  `module_count` counts the distinct modules bound by the system and its
  subsystems at any depth. `parts` as for `rows/3`.
  """
  def node_entries(address, node, views, connected?, parts \\ []) do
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
      %{
        key: key(address, root.local_name),
        address: address,
        equipment_id: node.equipment_id,
        local_name: root.local_name,
        target: target,
        connected?: connected?,
        module_count: module_count(root.local_name, by_name, module_names),
        members: members
      }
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
  The entries in tab order: most modules first, then by node address, then
  by local name in natural order.
  """
  def sort(entries),
    do: Enum.sort_by(entries, &{-&1.module_count, &1.address, Systems.natural_key(&1.local_name)})

  @doc "The entry whose members include the system `local_name` of the node at `address`, or nil."
  def current(entries, address, local_name) do
    Enum.find(entries, fn entry ->
      entry.address == address and Enum.any?(entry.members, &(&1.local_name == local_name))
    end)
  end

  @doc "Sets the node's connection state on its entries."
  def put_connected(entries, connected?),
    do: Enum.map(entries, &%{&1 | connected?: connected?})

  @doc """
  The page of the live view of the system `local_name` of the node at
  `address`, or of the distributed system at that path for
  `SecantServiceWeb.DistributedSystems.address/0`. The one place that knows.
  """
  def view_path(address, local_name) do
    if address == DistributedSystems.address(),
      do: ~p"/distributed/#{local_name}",
      else: ~p"/systems/#{address}/#{local_name}"
  end

  @doc """
  The page of the history of the distributed system at `path`, with `query`
  (`at`, `from`, `to`).
  """
  def history_path(path, query \\ []), do: ~p"/distributed/#{path}/history?#{query}"

  @doc "The key of a system, unique across nodes: `address/local_name`."
  def key(address, local_name), do: address <> "/" <> local_name
end
