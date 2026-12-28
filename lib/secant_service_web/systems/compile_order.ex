defmodule SecantServiceWeb.Systems.CompileOrder do
  @moduledoc """
  The order in which `SecantServiceWeb.Systems.Build` compiles the files of a
  definitions directory: a file after the files whose modules it refers to.

  Within one compile the Elixir compiler waits for a module only while that
  module is not loaded. On a reload every module still is, in its old version,
  so a file compiled together with a module it imports could be compiled
  against the old one: a function just added is "undefined", and a changed
  macro or struct silently has its old form. Compiled in this order, a file
  finds the new versions loaded. Unloading the old ones instead would leave
  open pages without them during the load.

  The references are read from the sources: module names, with the file's
  aliases expanded, and those in `~H` templates. Files that refer to each
  other in a circle are ordered by the references that matter while compiling
  (outside function bodies, or in an `import`, `require`, `use`, struct or a hook
  like `@before_compile`), then by the latter alone: a module in an attribute may be nothing but a name.
  Where these form a circle too, the files are compiled together. References no
  source shows, such as computed module names, are not seen.
  """

  # what these name is not called to compile them
  @type_attributes [:spec, :type, :typep, :opaque, :callback, :macrocallback]

  # the compiler calls what these name
  @hook_attributes [:before_compile, :after_compile, :on_definition, :derive]

  @type source :: {file :: Path.t(), Macro.t(), [module()]}

  @doc """
  Groups the files of `sources` (each with its syntax tree and the modules it
  defines), to be compiled one group after the other.
  """
  @spec groups([source()]) :: [[Path.t()]]
  def groups(sources) do
    files = for {file, _ast, names} <- sources, name <- names, into: %{}, do: {full(name), file}

    references =
      Map.new(sources, fn {file, ast, names} ->
        aliases = aliases(ast, names)

        {file,
         %{
           all: ast |> files_named(aliases, files) |> List.delete(file),
           compile: ast |> compile_time() |> files_named(aliases, files) |> List.delete(file),
           needed: ast |> needed() |> files_named(aliases, files) |> List.delete(file)
         }}
      end)

    order(Enum.map(sources, &elem(&1, 0)), references, [:all, :compile, :needed])
  end

  ## Ordering

  # each level holds the files that refer to files of earlier levels only;
  # circles follow the other files of their level
  defp order(files, _references, []), do: [files]

  defp order(files, references, [kind | finer]) do
    for level <- levels(files, &references[&1][kind]),
        {circles, single} = Enum.split_with(level, &match?([_, _ | _], &1)),
        group <- [Enum.concat(single) | Enum.flat_map(circles, &order(&1, references, finer))],
        group != [],
        do: Enum.sort(group)
  end

  defp levels(files, references) do
    graph = :digraph.new()

    try do
      Enum.each(files, &:digraph.add_vertex(graph, &1))
      # an edge to a file outside `files` is refused, which is right here
      for file <- files, used <- references.(file), do: :digraph.add_edge(graph, used, file)
      components = :digraph_utils.strong_components(graph)

      component_of =
        for component <- components, file <- component, into: %{}, do: {file, component}

      used_components = fn component ->
        for file <- component,
            used <- :digraph.in_neighbours(graph, file),
            component_of[used] != component,
            uniq: true,
            do: component_of[used]
      end

      components
      |> Map.new(&{&1, used_components.(&1)})
      |> peel([])
    after
      :digraph.delete(graph)
    end
  end

  # there are no circles between components, so some are always ready
  defp peel(waiting, levels) when waiting == %{}, do: Enum.reverse(levels)

  defp peel(waiting, levels) do
    ready =
      for {component, used} <- waiting,
          not Enum.any?(used, &is_map_key(waiting, &1)),
          do: component

    peel(Map.drop(waiting, ready), [ready | levels])
  end

  ## References

  # Names are compared as strings: a source may name modules that do not
  # exist, and need not create atoms for them.
  defp full(module) when is_atom(module), do: Atom.to_string(module)
  defp full(parts), do: "Elixir." <> Enum.join(parts, ".")

  defp files_named(ast, aliases, files) do
    for name <- names(ast),
        full <- expand(name, aliases),
        file = files[full],
        uniq: true,
        do: file
  end

  defp names(ast) do
    {_ast, names} =
      Macro.prewalk(ast, [], fn
        {{:., _, [base, :{}]}, _, children} = node, names ->
          {node, for({:__aliases__, _, parts} <- children, do: base(base) ++ parts) ++ names}

        {:__aliases__, _, parts} = node, names ->
          {node, [parts | names]}

        {:sigil_H, _, [{:<<>>, _, template} | _]} = node, names ->
          {node, template_names(template) ++ names}

        atom, names when is_atom(atom) ->
          {atom, [atom | names]}

        node, names ->
          {node, names}
      end)

    Enum.uniq(names)
  end

  defp template_names(template) do
    for text <- template,
        is_binary(text),
        [name] <- Regex.scan(~r/\b[A-Z]\w*(?:\.[A-Z]\w*)*/, text),
        do: String.split(name, ".")
  end

  # Every full name `name` can stand for. Where in the file an alias holds is
  # not considered: one reference too many only costs a little waiting.
  defp expand(atom, _aliases) when is_atom(atom), do: [full(atom)]

  # `Elixir.Org.A` is the full name, whatever `Org` is an alias of
  defp expand([:"Elixir" | [_ | _] = parts], _aliases), do: [full(parts)]

  defp expand([first | rest] = parts, aliases) do
    {targets, others} = Enum.split_with(aliases, fn {as, _target} -> as == key(first) end)
    expanded = Enum.flat_map(targets, fn {_as, target} -> expand(target ++ rest, others) end)

    if Enum.all?(parts, &(is_atom(&1) or is_binary(&1))),
      do: [full(parts) | expanded],
      else: expanded
  end

  defp key({:__MODULE__, _, _}), do: "__MODULE__"
  defp key(part) when is_atom(part) or is_binary(part), do: to_string(part)
  defp key(_part), do: nil

  # `{short name, parts it stands for}`, from `alias` and `require … as:`, and
  # from the file's own modules (nested ones have their short name there)
  defp aliases(ast, names) do
    {_ast, aliases} =
      Macro.prewalk(ast, [], fn
        {directive, _, [target | options]} = node, aliases when directive in [:alias, :require] ->
          {node, targets(target, options) ++ aliases}

        node, aliases ->
          {node, aliases}
      end)

    own =
      for name <- names,
          "Elixir." <> name <- [full(name)],
          parts = String.split(name, "."),
          as <- ["__MODULE__", List.last(parts)],
          do: {as, parts}

    Enum.uniq(own ++ aliases)
  end

  defp targets({{:., _, [base, :{}]}, _, children}, _options),
    do:
      for({:__aliases__, _, parts} <- children, do: {key(List.last(parts)), base(base) ++ parts})

  defp targets({:__aliases__, _, parts}, options) do
    case options do
      [[_ | _] = options] -> [{as(options[:as]) || key(List.last(parts)), parts}]
      _none -> [{key(List.last(parts)), parts}]
    end
  end

  # `alias __MODULE__, as: Root`
  defp targets({:__MODULE__, _, _} = module, [[_ | _] = options]) do
    case as(options[:as]) do
      nil -> []
      as -> [{as, [module]}]
    end
  end

  defp targets(_target, _options), do: []

  # what comes before the braces of `alias Org.{A, B}`: a name or `__MODULE__`
  defp base({:__aliases__, _, parts}), do: parts
  defp base(module), do: [module]

  defp as({:__aliases__, _, [as]}), do: key(as)
  defp as(_none), do: nil

  # `ast` without what only matters when the code runs: `alias` lines, types
  # and specs, and function bodies, except for the directives and structs in them
  defp compile_time(ast) do
    Macro.prewalk(ast, fn
      {:alias, _, [_ | _]} -> nil
      {:@, _, [{kind, _, [_ | _] = args}]} when kind in @type_attributes -> needed(args)
      {kind, meta, [head, body]} when kind in [:def, :defp] -> {kind, meta, [head, needed(body)]}
      node -> node
    end)
  end

  # the directives, compile hooks and structs in `body`, which name modules it cannot do without
  defp needed(body) do
    {_body, needed} =
      Macro.prewalk(body, [], fn
        {kind, _, [_ | _]} = node, needed when kind in [:import, :require, :use] ->
          {node, [node | needed]}

        {:@, _, [{kind, _, [_ | _] = args}]} = node, needed when kind in @hook_attributes ->
          {node, [args | needed]}

        {:%, _, [struct, _fields]} = node, needed ->
          {node, [struct | needed]}

        node, needed ->
          {node, needed}
      end)

    needed
  end
end
