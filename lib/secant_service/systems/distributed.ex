defmodule SecantService.Systems.Distributed do
  @moduledoc """
  Assembles SECoP systems spread over several nodes (draft RFC-110,
  "Distributed Systems").

  Each node declares the part of a system it provides, with the chain of
  systems up to a shared *root*: an entry of its `systems` property that no
  other entry of the node contains. Roots with the same local name on several
  nodes are one system. They are merged from the root down by role name, so
  the names of the subsystems stay local to each node, and a subsystem is
  identified by its path: `HZB_sotex_hotel1.slot1` is role `slot1` of the
  root `HZB_sotex_hotel1`.

  ## The virtual node

  An assembly carries a virtual `node`, shaped like a description: its
  `systems` property lists the merged systems by path, and its modules are
  the contributing nodes' modules, named `host:port/module`. Everything that
  reads one node (`SecantService.Systems`, the view matching) reads it
  unchanged; `modules` leads from its module names back to the nodes, and
  `roles` from the path of every module role to the node providing it.

  ## Problems

  `similar` are the other roots whose name differs only in case.

  An assembly with `problems` is invalid and has no usable virtual node. The
  nodes disagree on a system's schema, two nodes provide the same module
  role, a role is a module on one node and a subsystem on another, a
  reference leads nowhere or in a circle, or names differ only in case.

  Whether every required role is there is not checked: that takes the schema
  definitions, which the service does not read (secop-checker does).

  The nodes control what is merged here, so nothing raises, and an assembly
  is given up past 5000 systems (subsystems shared at many levels multiply).
  """

  alias SecantService.NodeGroups
  alias SecantService.Systems
  alias SecantService.Topics

  @max_systems 5_000

  @type contributor :: %{
          node_id: Topics.node_id(),
          address: String.t(),
          equipment_id: String.t() | nil,
          uuid: String.t()
        }

  @type t :: %{
          # added by `SecantServiceWeb.DistributedSystems`
          optional(:sources) => %{acquisition: map(), activity: map()},
          root: String.t(),
          system: String.t(),
          version: non_neg_integer(),
          description: String.t() | nil,
          contributors: [contributor()],
          similar: [String.t()],
          problems: [String.t()],
          node: map(),
          modules: %{String.t() => {Topics.node_id(), struct()}},
          roles: %{String.t() => Topics.node_id()}
        }

  @doc """
  The assemblies of `nodes` (`[{node_id, description}]`), one per root name,
  ordered by it, including those with a single contributor. Of several nodes
  with one equipment id only one takes part: the first by address that is not
  in `disconnected`, or the first if all are. A node whose address changed
  keeps its services at the old one, where it is never connected again.
  """
  @spec assemble([{Topics.node_id(), map()}], [Topics.node_id()]) :: [t()]
  def assemble(nodes, disconnected \\ []) do
    disconnected = MapSet.new(disconnected)

    parts =
      nodes
      |> Enum.map(&unnamed/1)
      |> Enum.sort_by(fn {id, _} ->
        {MapSet.member?(disconnected, id), Topics.node_address(id)}
      end)
      |> Enum.uniq_by(fn {node_id, node} -> node.equipment_id || node_id end)
      |> Enum.sort_by(fn {node_id, _} -> Topics.node_address(node_id) end)
      |> Enum.map(&part/1)

    by_root =
      for(part <- parts, root <- part.roots, do: {root, part})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    spellings = by_root |> Map.keys() |> Enum.group_by(&String.downcase/1)

    by_root
    |> Enum.sort_by(fn {root, _} -> Systems.natural_key(root) end)
    |> Enum.map(fn {root, parts} ->
      others = spellings[String.downcase(root)] -- [root]
      assembly(root, parts, Enum.filter(others, &on_other_node?(by_root[&1], parts)))
    end)
  end

  # nodes with a blank equipment id are not one and the same
  defp unnamed({node_id, %{equipment_id: ""} = node}), do: {node_id, %{node | equipment_id: nil}}
  defp unnamed(node), do: node

  # whether two roots, declared by `parts` and `other_parts`, are on
  # different nodes: one node may well have two names of its own
  defp on_other_node?(other_parts, parts),
    do: (other_parts ++ parts) |> Enum.uniq_by(& &1.node_id) |> length() > 1

  @doc """
  The problems that are more than another spelling of the name: those of a
  system that is remembered under it.
  """
  def clashes(assembly),
    do: assembly.problems -- Enum.map(assembly.similar, &spelling_problem(assembly.root, &1))

  @doc "The problem of `root` with an other root in `similar`."
  def spelling_problem(root, other), do: "“#{root}” and “#{other}” differ only in letter case"

  @doc "The name of a module in an assembly's virtual node."
  def module_name(node_id, module), do: Topics.node_address(node_id) <> "/" <> module

  @doc "The names of the systems of `node` that no other system of it contains."
  def roots(node), do: roots(entries(node), modules(node))

  @doc "The paths of the module roles of the system `root` that `node` provides."
  def roles(node, root) do
    case Enum.find(assemble([{node_id(node), node}]), &(&1.root == root)) do
      nil -> []
      assembly -> Map.keys(assembly.roles)
    end
  end

  @doc "The node id of a stored session."
  def node_id(%{host: host, port: port}), do: {String.to_charlist(host), port}

  defp roots(entries, modules) do
    contained =
      for {_, entry} <- entries,
          {_role, target} <- entry.roles,
          target != entry.local_name,
          not is_map_key(modules, target),
          into: MapSet.new(),
          do: target

    entries |> Map.keys() |> Enum.reject(&MapSet.member?(contained, &1))
  end

  defp entries(node), do: node |> Systems.entries() |> Map.new(&{&1.local_name, &1})

  defp modules(node) do
    for %{name: name} = m when is_binary(name) <- node.modules || [], into: %{}, do: {name, m}
  end

  defp part({node_id, node}) do
    entries = entries(node)
    modules = modules(node)

    %{
      node_id: node_id,
      address: Topics.node_address(node_id),
      node: node,
      entries: entries,
      modules: modules,
      roots: roots(entries, modules)
    }
  end

  defp assembly(root, parts, other_spellings) do
    acc = %{systems: %{}, modules: %{}, roles: %{}, problems: []}

    acc =
      Enum.reduce(other_spellings, acc, fn other, acc ->
        problem(acc, spelling_problem(root, other))
      end)

    acc = if usable_name?(root), do: acc, else: problem(acc, "“#{root}” is not a SECoP name")
    acc = merge(acc, root, Enum.map(parts, &{&1, root, [root]}))
    top = hd(parts).entries[root]

    %{
      root: root,
      system: top.system,
      version: top.version,
      description: top.description,
      contributors:
        for part <- parts do
          %{
            node_id: part.node_id,
            address: part.address,
            equipment_id: part.node.equipment_id,
            uuid: part.node.uuid
          }
        end,
      similar: other_spellings,
      problems: acc.problems |> Enum.reverse() |> Enum.uniq(),
      node: %{
        equipment_id: root,
        modules: for({name, {_id, module}} <- acc.modules, do: %{module | name: name}),
        custom_properties: %{"systems" => acc.systems}
      },
      modules: acc.modules,
      roles: acc.roles
    }
  end

  # Merges the entries that `sources` (`[{part, local_name, visited}]`) have
  # for the system at `path`, and its subsystems below it. `visited` are the
  # node's entries on the way there.
  defp merge(acc, _path, _sources) when map_size(acc.systems) >= @max_systems,
    do: problem(acc, "more than #{@max_systems} systems")

  defp merge(acc, path, sources) do
    [{_, first} | _] =
      entries = Enum.map(sources, fn {part, name, _} -> {part, part.entries[name]} end)

    # its place is taken before its subsystems, so that depth counts as well
    acc = %{acc | systems: Map.put(acc.systems, path, %{})}
    acc = check_schema(acc, path, entries)

    # role => [{part, target, visited}], in the order of the nodes
    roles =
      for {part, name, visited} <- sources, {role, target} <- part.entries[name].roles do
        {role, {part, target, visited}}
      end
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    acc = check_role_names(acc, path, roles |> Map.keys() |> Enum.sort())

    {targets, acc} =
      roles
      # below a name with a `.` two systems could share a path, and the limit
      # on their number would count them once
      |> Enum.filter(fn {role, _} -> usable_name?(role) end)
      |> Enum.sort_by(fn {role, _} -> Systems.natural_key(role) end)
      |> Enum.flat_map_reduce(acc, fn {role, targets}, acc ->
        merge_role(acc, path <> "." <> role, role, targets)
      end)

    entry = %{
      "system" => "#{first.system}:#{first.version}",
      "description" => first.description,
      "modules" => Map.new(targets)
    }

    %{acc | systems: Map.put(acc.systems, path, entry)}
  end

  defp merge_role(acc, path, role, targets) do
    kinds =
      Enum.group_by(targets, fn {part, target, _} ->
        cond do
          is_map_key(part.modules, target) -> :module
          is_map_key(part.entries, target) -> :system
          true -> :nothing
        end
      end)

    case kinds do
      %{nothing: [{part, target, _} | _]} ->
        {[], problem(acc, "#{path}: “#{target}” does not exist on #{label(part)}")}

      %{module: [{module_part, _, _} | _], system: [{system_part, _, _} | _]} ->
        {[],
         problem(
           acc,
           "#{path} is a module on #{label(module_part)} and a system on #{label(system_part)}"
         )}

      %{module: [{part, target, _}]} ->
        name = module_name(part.node_id, target)
        modules = Map.put(acc.modules, name, {part.node_id, part.modules[target]})
        roles = Map.put(acc.roles, path, part.node_id)
        {[{role, name}], %{acc | modules: modules, roles: roles}}

      %{module: [_, _ | _] = several} ->
        {[],
         problem(acc, "#{path} is provided by " <> Enum.map_join(several, " and ", &provider/1))}

      %{system: sources} ->
        merge_subsystem(acc, path, role, sources)
    end
  end

  defp merge_subsystem(acc, path, role, sources) do
    case Enum.find(sources, fn {_, target, visited} -> target in visited end) do
      nil ->
        sources = for {part, target, visited} <- sources, do: {part, target, [target | visited]}
        {[{role, path}], merge(acc, path, sources)}

      {part, target, _} ->
        {[], problem(acc, "#{path}: “#{target}” contains itself on #{label(part)}")}
    end
  end

  defp check_schema(acc, path, [{part, first} | rest]) do
    Enum.reduce(rest, acc, fn {other_part, other}, acc ->
      if {other.system, other.version} == {first.system, first.version} do
        acc
      else
        problem(
          acc,
          "#{path} is a #{first.system}:#{first.version} on #{label(part)} and " <>
            "a #{other.system}:#{other.version} on #{label(other_part)}"
        )
      end
    end)
  end

  defp check_role_names(acc, path, roles) do
    acc =
      Enum.reduce(roles, acc, fn role, acc ->
        if usable_name?(role),
          do: acc,
          else: problem(acc, "#{path}: role “#{role}” is not a SECoP name")
      end)

    roles
    |> Enum.group_by(&String.downcase/1)
    |> Enum.reduce(acc, fn
      {_, [a, b | _]}, acc ->
        problem(acc, "#{path}: roles “#{a}” and “#{b}” differ only in letter case")

      _, acc ->
        acc
    end)
  end

  # `.` separates the roles of a path, `/` a node from its module
  defp usable_name?(name), do: name != "" and not String.contains?(name, [".", "/"])

  defp provider({part, target, _}), do: "#{label(part)} (#{target})"
  defp label(part), do: NodeGroups.name(part.node.equipment_id, part.address)
  defp problem(acc, text), do: %{acc | problems: [text | acc.problems]}
end
