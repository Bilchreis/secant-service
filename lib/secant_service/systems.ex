defmodule SecantService.Systems do
  @moduledoc """
  The SECoP systems (RFC-104) of a node, read from its `systems` property. That maps local
  system names to entries such as

      "mag5t_x": {"system": "PowerSupply:0", "description": "X axis",
                  "modules": {"current": "magcur_x", "voltage": "magvolt_x"}}

  A role whose value names a module of the node binds that module. One whose value names
  another entry makes that entry a subsystem. A value that names both is the module.

  The node controls the content: malformed shapes are skipped, nothing raises. Keys can be
  strings (a stored node) or atoms (straight from a description).
  """

  alias SecantService.Systems.Binding

  @doc """
  The `SecantService.Systems.Binding`s of every bound module, by module name, each list
  ordered by local system name.
  """
  def bindings(node) do
    module_names = node |> module_names() |> MapSet.new()
    entries = entries(node)
    local_names = MapSet.new(entries, & &1.local_name)

    {bound, edges} =
      Enum.reduce(entries, {[], []}, fn entry, acc ->
        Enum.reduce(entry.roles, acc, fn {role, value}, {bound, edges} ->
          cond do
            MapSet.member?(module_names, value) ->
              {[{entry, role, value} | bound], edges}

            MapSet.member?(local_names, value) and value != entry.local_name ->
              {bound, [{value, entry, role} | edges]}

            true ->
              {bound, edges}
          end
        end)
      end)

    containers =
      edges
      |> Enum.group_by(fn {inner, _outer, _role} -> inner end, fn {_, outer, role} ->
        {outer, role}
      end)
      |> Map.new(fn {inner, outers} ->
        {inner, Enum.sort_by(outers, fn {outer, role} -> {outer.local_name, role} end)}
      end)

    bound
    |> Enum.map(fn {entry, role, module} ->
      %Binding{
        local_name: entry.local_name,
        system: entry.system,
        version: entry.version,
        role: role,
        module: module,
        description: entry.description,
        parents: parents(entry.local_name, containers, MapSet.new([entry.local_name]))
      }
    end)
    |> Enum.group_by(& &1.module)
    |> Map.new(fn {module, list} -> {module, Enum.sort_by(list, &{&1.local_name, &1.role})} end)
  end

  @doc """
  The systems of `node` as a forest, ordered naturally by local name. The roots are those
  that are no other's subsystem:

      %{local_name:, system:, version:, description:, repeat?: false,
        modules: [{role, module_name}], subsystems: [{role, system}]}

  Each entry is expanded once, where it is first reached. A later reference to it (a shared
  subsystem, or a cycle) is a leaf with `repeat?: true`. Entries only reachable through a
  cycle are roots.

  The roots named in `last` come after all others, so what they share is expanded elsewhere.
  """
  def tree(node, last \\ []) do
    module_names = node |> module_names() |> MapSet.new()

    entries =
      node |> entries() |> Enum.sort_by(&{&1.local_name in last, natural_key(&1.local_name)})

    by_name = Map.new(entries, &{&1.local_name, &1})

    contained =
      for entry <- entries,
          {_role, value} <- entry.roles,
          not MapSet.member?(module_names, value),
          value != entry.local_name,
          is_map_key(by_name, value),
          into: MapSet.new(),
          do: value

    {roots, cycles} = Enum.split_with(entries, &(not MapSet.member?(contained, &1.local_name)))

    # `seen` is a map used as a set of the entries expanded so far
    {trees, seen} = Enum.map_reduce(roots, %{}, &tree_node(&1, by_name, module_names, &2))

    {rest, _seen} =
      Enum.flat_map_reduce(cycles, seen, fn entry, seen ->
        if is_map_key(seen, entry.local_name) do
          {[], seen}
        else
          {tree, seen} = tree_node(entry, by_name, module_names, seen)
          {[tree], seen}
        end
      end)

    trees ++ rest
  end

  defp tree_node(entry, by_name, module_names, seen) do
    seen = Map.put(seen, entry.local_name, true)
    roles = Enum.sort_by(entry.roles, &natural_key(elem(&1, 0)))

    modules = for {role, value} <- roles, MapSet.member?(module_names, value), do: {role, value}

    {subsystems, seen} =
      roles
      |> Enum.filter(fn {_role, value} ->
        not MapSet.member?(module_names, value) and is_map_key(by_name, value) and
          value != entry.local_name
      end)
      |> Enum.map_reduce(seen, fn {role, value}, seen ->
        if is_map_key(seen, value) do
          {{role, %{tree_leaf(by_name[value]) | repeat?: true}}, seen}
        else
          {sub, seen} = tree_node(by_name[value], by_name, module_names, seen)
          {{role, sub}, seen}
        end
      end)

    {%{tree_leaf(entry) | modules: modules, subsystems: subsystems}, seen}
  end

  defp tree_leaf(entry) do
    %{
      local_name: entry.local_name,
      system: entry.system,
      version: entry.version,
      description: entry.description,
      repeat?: false,
      modules: [],
      subsystems: []
    }
  end

  @doc """
  The sort key of a name in natural order: `"mfc_10"` sorts after `"mfc_9"`,
  and upper and lower case count only between names that are otherwise equal.
  """
  def natural_key(name) when is_binary(name),
    do: {name |> String.downcase() |> scan_natural([]), name}

  defp scan_natural(<<>>, acc), do: Enum.reverse(acc)

  defp scan_natural(<<c, _::binary>> = bin, acc) when c in ?0..?9 do
    {n, rest} = take_digits(bin, 0)
    scan_natural(rest, [{0, n, ""} | acc])
  end

  defp scan_natural(bin, acc) do
    {text, rest} = take_non_digits(bin, 0)
    scan_natural(rest, [{1, 0, text} | acc])
  end

  defp take_digits(<<c, rest::binary>>, acc) when c in ?0..?9,
    do: take_digits(rest, acc * 10 + (c - ?0))

  defp take_digits(rest, acc), do: {acc, rest}

  defp take_non_digits(bin, len) when len < byte_size(bin) do
    if :binary.at(bin, len) in ?0..?9 do
      {binary_part(bin, 0, len), binary_part(bin, len, byte_size(bin) - len)}
    else
      take_non_digits(bin, len + 1)
    end
  end

  defp take_non_digits(bin, _len), do: {bin, <<>>}

  @doc """
  What a role path of the entry `local_name` leads to: a role (`"current"`), or roles into
  its subsystems joined with `.` (`"X.current"`, role `current` of the subsystem in role `X`).

  `{:module, module_name}`, `{:system, local_name}` for another entry, or `:error`, also for
  a path that enters an entry twice. Role names with a `.` can't be addressed.
  """
  def resolve(node, local_name, role_path)
      when is_binary(local_name) and is_binary(role_path) do
    by_name = node |> entries() |> Map.new(&{&1.local_name, &1})
    module_names = node |> module_names() |> MapSet.new()

    walk(
      by_name,
      module_names,
      local_name,
      String.split(role_path, "."),
      MapSet.new([local_name])
    )
  end

  def resolve(_node, _local_name, _role_path), do: :error

  defp walk(by_name, module_names, entry_name, [role | rest], visited) do
    with %{roles: roles} <- Map.get(by_name, entry_name),
         false <- String.contains?(role, "."),
         {^role, value} <- List.keyfind(roles, role, 0) do
      cond do
        MapSet.member?(module_names, value) ->
          if rest == [], do: {:module, value}, else: :error

        is_map_key(by_name, value) and not MapSet.member?(visited, value) ->
          if rest == [],
            do: {:system, value},
            else: walk(by_name, module_names, value, rest, MapSet.put(visited, value))

        true ->
          :error
      end
    else
      _ -> :error
    end
  end

  @max_paths 1_000

  @doc """
  The subsystems of the entry `local_name` by the role paths to them, `%{role_path =>
  local_name}`, for `resolve/3`. Only the shortest #{@max_paths}: shared subsystems multiply
  the paths.
  """
  def subsystem_paths(node, local_name) do
    by_name = node |> entries() |> Map.new(&{&1.local_name, &1})
    module_names = node |> module_names() |> MapSet.new()

    below = fn {path, name, visited} ->
      for {role, value} <- by_name[name].roles,
          not String.contains?(role, "."),
          not MapSet.member?(module_names, value),
          is_map_key(by_name, value),
          not MapSet.member?(visited, value),
          do: {path ++ [role], value, MapSet.put(visited, value)}
    end

    if is_map_key(by_name, local_name),
      do: subsystem_paths([{[], local_name, MapSet.new([local_name])}], below, %{}),
      else: %{}
  end

  # level by level, `found` being what the levels above gave
  defp subsystem_paths(level, below, found) do
    next = level |> Stream.flat_map(below) |> Enum.take(@max_paths - map_size(found))
    found = Enum.into(next, found, fn {path, name, _} -> {Enum.join(path, "."), name} end)
    if next == [], do: found, else: subsystem_paths(next, below, found)
  end

  def references(node), do: node |> entries() |> Enum.map(&"#{&1.system}:#{&1.version}")

  @doc """
  Parses a system reference `Name:version` as `{:ok, name, version}` or `:error`. Without a
  `:` the version is 0. RFC-104 defines no syntax for it; this is the one of the schemas.
  """
  def parse_reference(reference) when is_binary(reference) do
    case String.split(reference, ":") do
      [name] ->
        if name == "", do: :error, else: {:ok, name, 0}

      parts ->
        {name_parts, [suffix]} = Enum.split(parts, -1)
        name = Enum.join(name_parts, ":")

        with true <- name != "",
             true <- Regex.match?(~r/\A\d+\z/, suffix),
             {version, ""} <- Integer.parse(suffix) do
          {:ok, name, version}
        else
          _ -> :error
        end
    end
  end

  def parse_reference(_), do: :error

  # The systems around `local_name`, innermost first. Of several the first by name is
  # followed, and none twice.
  defp parents(local_name, containers, visited) do
    case Enum.find(Map.get(containers, local_name, []), fn {outer, _} ->
           not MapSet.member?(visited, outer.local_name)
         end) do
      nil ->
        []

      {outer, role} ->
        parent = %{
          local_name: outer.local_name,
          system: outer.system,
          version: outer.version,
          role: role
        }

        [parent | parents(outer.local_name, containers, MapSet.put(visited, outer.local_name))]
    end
  end

  defp module_names(%{modules: modules}) when is_list(modules) do
    for %{name: name} <- modules, is_binary(name), do: name
  end

  defp module_names(_), do: []

  @doc """
  The valid entries of the `systems` property, subsystems included, as
  `%{local_name:, system:, version:, description:, roles: [{role, value}]}`.
  """
  def entries(node) do
    case systems_property(node) do
      systems when is_map(systems) ->
        for {local_name, entry} <- systems,
            local_name = name_string(local_name),
            local_name != nil,
            parsed = parse_entry(local_name, entry),
            parsed != nil,
            do: parsed

      _ ->
        []
    end
  end

  defp systems_property(%{custom_properties: props}) when is_map(props),
    do: Map.get(props, "systems") || Map.get(props, :systems)

  defp systems_property(_), do: nil

  defp parse_entry(local_name, entry) when is_map(entry) do
    with {:ok, system, version} <- parse_reference(field(entry, "system", :system)),
         modules when is_map(modules) <- field(entry, "modules", :modules) do
      description =
        case field(entry, "description", :description) do
          d when is_binary(d) -> d
          _ -> nil
        end

      roles =
        for {role, value} <- modules,
            role = name_string(role),
            value = name_string(value),
            role != nil and value != nil,
            do: {role, value}

      %{
        local_name: local_name,
        system: system,
        version: version,
        description: description,
        roles: roles
      }
    else
      _ -> nil
    end
  end

  defp parse_entry(_local_name, _entry), do: nil

  defp field(map, key, atom_key), do: Map.get(map, key) || Map.get(map, atom_key)

  defp name_string(name) when is_binary(name), do: name

  defp name_string(name) when is_atom(name) and not is_nil(name) and not is_boolean(name),
    do: Atom.to_string(name)

  defp name_string(_), do: nil
end
