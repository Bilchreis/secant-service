defmodule SecantServiceWeb.Systems.Build do
  @moduledoc """
  Compiles a directory of system definition sources into the running VM, and
  undoes a load that did not succeed. Stateless: whoever runs a load (see
  `SecantServiceWeb.Systems.Load`) keeps the active build and decides what
  happens with the result.

  `load/2` runs, in order:

    1. scan `**/*.ex` below the directory;
    2. parse every file and read its `defmodule` names, refusing syntax
       errors, names the service or a dependency owns (*foreign* names, see
       `foreign?/1`) and names defined in two files, before anything is
       compiled;
    3. compile with `Kernel.ParallelCompiler`, a file after those it refers to
       (see `SecantServiceWeb.Systems.CompileOrder`), keeping each module's bytecode
       (with the compiler options `:ignore_module_conflict` and `:debug_info`
       set for the compile);
    4. refuse foreign names again, now those the compiler produced, and
       calls to directory modules the directory no longer defines;
    5. check the contract of every system definition and its role modules.

  The compiler puts each module into effect as soon as it has compiled, also
  when a later file fails, so a load that does not return `{:ok, build}` must
  be followed by `rollback/2`.

  Diagnostics have one shape whatever their source:
  `%{severity: :error | :warning, message: String.t(), file: String.t() | nil,
  position: term()}`, the file relative to the directory.
  """

  alias Phoenix.HTML.Safe
  alias SecantService.PlotDB.ArrayPlot
  alias SecantService.PlotDB.LinesPlot
  alias SecantServiceWeb.Systems.CompileOrder

  @type diagnostic :: %{
          severity: :error | :warning,
          message: String.t(),
          file: String.t() | nil,
          position: term()
        }

  @type t :: %{
          modules: %{module() => {String.t(), binary()}},
          definitions: [module()],
          warnings: [diagnostic()]
        }

  @doc "A build with nothing in it: the active build before the first load."
  @spec empty() :: t()
  def empty, do: %{modules: %{}, definitions: [], warnings: []}

  @doc """
  Loads every `.ex` file below `dir`, replacing modules of the same name.
  `report` is called with lists of module names of this attempt as they
  become known: first those read from the sources, then each compiled
  module.

  Returns `{:ok, build}` or `{:error, diagnostics}` and undoes nothing.
  """
  @spec load(Path.t(), ([module()] -> any())) :: {:ok, t()} | {:error, [diagnostic()]}
  def load(dir, report \\ fn _names -> :ok end) do
    with {:ok, files} <- scan(dir),
         {:ok, sources} <- parse(dir, files),
         names = Enum.flat_map(sources, &elem(&1, 2)),
         _ = report.(names),
         {:ok, modules, warnings} <- compile(dir, groups(dir, sources, names), report),
         :ok <- check_foreign_compiled(modules),
         :ok <- check_stale_calls(modules),
         definitions = definitions(modules),
         :ok <- check_contracts(definitions, modules) do
      {:ok, %{modules: modules, definitions: definitions, warnings: warnings}}
    end
  end

  ## 1. Scan

  defp scan(dir) do
    if File.dir?(dir) do
      {:ok, dir |> Path.join("**/*.ex") |> Path.wildcard() |> Enum.sort()}
    else
      {:error, [error("directory #{dir} does not exist", nil)]}
    end
  end

  ## 2. Parse and name check

  defp parse(dir, files) do
    parsed = Enum.map(files, &parse_file(dir, &1))

    case for {:error, diagnostic} <- parsed, do: diagnostic do
      [] -> check_names(for {:ok, file, ast, names} <- parsed, do: {file, ast, names})
      errors -> {:error, errors}
    end
  end

  # The paths are the files below the definitions directory, which comes
  # from the environment only (trust model: see SecantServiceWeb.Systems.Loader).
  # sobelow_skip ["Traversal.FileModule"]
  defp parse_file(dir, file) do
    relative = Path.relative_to(file, dir)

    case Code.string_to_quoted(File.read!(file), file: relative, columns: true) do
      {:ok, ast} ->
        {:ok, relative, ast, defined_names(ast, nil)}

      {:error, {meta, message, token}} ->
        {:error, error(syntax_message(message) <> token, relative, {meta[:line], meta[:column]})}
    end
  end

  defp syntax_message({prefix, suffix}), do: prefix <> suffix
  defp syntax_message(message), do: message

  # the `defmodule` names in `ast`, following nesting; names that are not
  # literal are left to the check after compiling
  defp defined_names({:defmodule, _, [alias_ast, [do: body]]}, parent) do
    case module_name(alias_ast, parent) do
      nil -> defined_names(body, parent)
      name -> [name | defined_names(body, name)]
    end
  end

  defp defined_names({_, _, args}, parent) when is_list(args),
    do: Enum.flat_map(args, &defined_names(&1, parent))

  defp defined_names({left, right}, parent),
    do: defined_names(left, parent) ++ defined_names(right, parent)

  defp defined_names(list, parent) when is_list(list),
    do: Enum.flat_map(list, &defined_names(&1, parent))

  defp defined_names(_ast, _parent), do: []

  defp module_name(atom, _parent) when is_atom(atom) and not is_nil(atom), do: atom

  # Module names from the directory's sources: compiling them creates these
  # atoms anyway, and the directory is the operator's (see the Loader's
  # trust model).
  # sobelow_skip ["DOS.ModuleConcat"]
  defp module_name({:__aliases__, _, [{:__MODULE__, _, _} | rest]}, parent)
       when not is_nil(parent),
       do: if(Enum.all?(rest, &is_atom/1), do: Module.concat([parent | rest]))

  # sobelow_skip ["DOS.ModuleConcat"]
  defp module_name({:__aliases__, _, parts}, parent) do
    if Enum.all?(parts, &is_atom/1) do
      if parent, do: Module.concat([parent | parts]), else: Module.concat(parts)
    end
  end

  defp module_name(_ast, _parent), do: nil

  defp check_names(sources) do
    files = for {file, _ast, names} <- sources, do: {file, names}

    foreign =
      for {file, names} <- files, name <- names, foreign?(name) do
        error("#{inspect(name)} is a module of the service or a dependency", file)
      end

    # a module defined twice, in two files or in one
    duplicate =
      files
      |> Enum.flat_map(fn {file, names} -> Enum.map(names, &{&1, file}) end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.filter(fn {_name, in_files} -> length(in_files) > 1 end)
      |> Enum.map(fn {name, [file | _] = in_files} ->
        error("#{inspect(name)} is defined more than once: #{Enum.join(in_files, ", ")}", file)
      end)

    case foreign ++ duplicate do
      [] -> {:ok, sources}
      errors -> {:error, errors}
    end
  end

  @doc """
  Whether `module` belongs to the service, a dependency or the VM: it has an
  object file on the code path, or is preloaded. True of every module of the
  release and of none compiled from the directory, whether loaded or not.
  """
  @spec foreign?(module()) :: boolean()
  def foreign?(module) do
    :code.where_is_file(String.to_charlist(Atom.to_string(module) <> ".beam")) != :non_existing or
      module in :erlang.pre_loaded()
  end

  ## 3. Compile

  # VM-wide, so set only for the compile: replacing the directory's own
  # modules is the point, and the stale-call check reads the abstract code
  # (`mix test`, for one, turns debug info off)
  @compile_options [ignore_module_conflict: true, debug_info: true]

  @doc "The current values of the compiler options a load sets, to put back later."
  @spec compiler_options() :: keyword()
  def compiler_options,
    do: for({key, _} <- @compile_options, do: {key, Code.get_compiler_option(key)})

  @doc "Puts back compiler options saved with `compiler_options/0`."
  @spec put_compiler_options(keyword()) :: :ok
  def put_compiler_options(options),
    do: Enum.each(options, fn {key, value} -> Code.put_compiler_option(key, value) end)

  # With none of the modules loaded, as on the first load, the compiler finds
  # the order itself.
  defp groups(dir, sources, names) do
    groups =
      if Enum.any?(names, &:code.is_loaded/1),
        do: CompileOrder.groups(sources),
        else: [Enum.map(sources, &elem(&1, 0))]

    for group <- groups, group != [], do: Enum.map(group, &Path.join(dir, &1))
  end

  defp compile(dir, groups, report) do
    previous = compiler_options()
    put_compiler_options(@compile_options)
    parent = self()
    key = make_ref()

    each_module = fn file, module, bytecode ->
      report.([module])
      send(parent, {key, module, Path.relative_to(file, dir), bytecode})
    end

    result =
      try do
        compile_groups(groups, each_module)
      after
        put_compiler_options(previous)
      end

    compiled = collect_compiled(key, %{})

    case result do
      {:ok, warnings} ->
        {:ok, compiled, Enum.map(warnings, &diagnostic(&1, dir))}

      {:error, errors} ->
        {:error,
         errors
         |> Enum.reject(&String.contains?(&1.message, "(errors have been logged)"))
         |> Enum.map(&diagnostic(&1, dir))}
    end
  end

  # stops at the first group with an error
  defp compile_groups(groups, each_module) do
    Enum.reduce_while(groups, {:ok, []}, fn files, {:ok, warnings} ->
      case Kernel.ParallelCompiler.compile(files,
             return_diagnostics: true,
             each_module: each_module
           ) do
        {:ok, _modules, more} -> {:cont, {:ok, warnings ++ all_diagnostics(more)}}
        {:error, errors, _warnings} -> {:halt, {:error, errors}}
      end
    end)
  end

  defp collect_compiled(key, acc) do
    receive do
      {^key, module, file, bytecode} ->
        collect_compiled(key, Map.put(acc, module, {file, bytecode}))
    after
      0 -> acc
    end
  end

  defp all_diagnostics(%{compile_warnings: compile, runtime_warnings: runtime}),
    do: compile ++ runtime

  defp diagnostic(%{severity: severity, message: message, file: file, position: position}, dir) do
    %{
      severity: severity,
      message: message,
      file: file && Path.relative_to(file, dir),
      position: position
    }
  end

  ## 4. Foreign check on the compiled names

  defp check_foreign_compiled(modules) do
    case for {module, {file, _}} <- modules, foreign?(module), do: {module, file} do
      [] ->
        :ok

      foreign ->
        {:error,
         for {module, file} <- foreign do
           error("#{inspect(module)} is a module of the service or a dependency", file)
         end}
    end
  end

  # A module the build calls or captures but does not define, still loaded from an
  # earlier build: the compiler sees it loaded and does not warn, and it is
  # removed a generation later, when the call would start to fail. Modules
  # that are not loaded at all get the compiler's own warning.
  defp check_stale_calls(modules) do
    callers =
      for {module, {file, bytecode}} <- modules,
          called <- called_modules(bytecode),
          not Map.has_key?(modules, called),
          do: {called, {module, file}}

    stale =
      callers
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.filter(&(:code.is_loaded(&1) != false and not foreign?(&1)))
      |> MapSet.new()

    case for {called, {module, file}} <- callers, called in stale, do: {called, module, file} do
      [] ->
        :ok

      calls ->
        {:error,
         for {called, module, file} <- Enum.uniq(calls) do
           error(
             "#{inspect(module)} calls #{inspect(called)}, which is not defined in the directory " <>
               "or the service (it is only left over in memory, e.g. from an earlier load)",
             file
           )
         end}
    end
  end

  # The modules `bytecode` calls or captures. Two sources, as each misses
  # something: the import table lacks captures (`&M.f/1`, literals since
  # OTP 23), the abstract code lacks `apply/3` with a literal module (turned
  # into a call after it is taken). The abstract code is there because the
  # compile sets `debug_info`.
  defp called_modules(bytecode) do
    imports =
      case :beam_lib.chunks(bytecode, [:imports]) do
        {:ok, {_module, [imports: imports]}} -> Enum.map(imports, &elem(&1, 0))
        _error -> []
      end

    walked =
      case :beam_lib.chunks(bytecode, [:abstract_code]) do
        {:ok, {_module, [abstract_code: {:raw_abstract_v1, forms}]}} ->
          forms |> remote_modules(MapSet.new()) |> MapSet.to_list()

        _no_debug_info ->
          []
      end

    Enum.uniq(imports ++ walked)
  end

  # a remote call `M.f(…)`, and an external fun `&M.f/1`
  defp remote_modules({:remote, _, {:atom, _, module}, function}, acc),
    do: remote_modules(function, MapSet.put(acc, module))

  defp remote_modules({:function, {:atom, _, module}, _function, _arity}, acc),
    do: MapSet.put(acc, module)

  defp remote_modules(form, acc) when is_tuple(form),
    do: form |> Tuple.to_list() |> remote_modules(acc)

  defp remote_modules(forms, acc) when is_list(forms),
    do: Enum.reduce(forms, acc, &remote_modules/2)

  defp remote_modules(_leaf, acc), do: acc

  ## 5. Contract check

  defp definitions(modules) do
    modules
    |> Map.keys()
    |> Enum.filter(&behaviour?(&1, SecantServiceWeb.SystemDefinition))
    |> Enum.sort()
  end

  defp behaviour?(module, behaviour) do
    module.module_info(:attributes)
    |> Keyword.get_values(:behaviour)
    |> List.flatten()
    |> Enum.member?(behaviour)
  end

  defp check_contracts(definitions, modules) do
    case Enum.flat_map(definitions, &check_definition(&1, modules)) do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  defp check_definition(definition, modules) do
    file = modules |> Map.get(definition, {nil, nil}) |> elem(0)
    breach = &error("#{inspect(definition)}: " <> &1, file)

    with {:ok, system} when is_binary(system) and system != "" <- call(definition, :system),
         {:ok, versions} <- call(definition, :versions),
         true <- is_list(versions) and Enum.all?(versions, &(is_integer(&1) and &1 >= 0)) do
      Enum.flat_map(versions, fn version ->
        check_version(definition, version, modules, breach) ++
          check_view(definition, version, breach) ++
          check_thumbnail(definition, version, breach)
      end)
    else
      {:error, message} -> [breach.(message)]
      {:ok, _system} -> [breach.("system/0 must return a non-empty string")]
      false -> [breach.("versions/0 must return a list of non-negative integers")]
    end
  end

  defp check_version(definition, version, modules, breach) do
    case call(definition, :roles, [version]) do
      {:ok, roles} when is_map(roles) ->
        if Enum.all?(roles, fn {name, role} -> is_binary(name) and is_atom(role) end) do
          Enum.flat_map(roles, fn {name, role} -> check_role(name, role, modules, breach) end)
        else
          [breach.("roles(#{version}) must map role names (strings) to modules")]
        end

      {:ok, _other} ->
        [breach.("roles(#{version}) must return a map")]

      {:error, message} ->
        [breach.(message)]
    end
  end

  # `view/1` is optional; when a definition gives it, it is checked per
  # version like the other callbacks
  defp check_view(definition, version, breach) do
    if function_exported?(definition, :view, 1) do
      case call(definition, :view, [version]) do
        {:ok, view} ->
          if view?(view),
            do: [],
            else: [
              breach.(
                "view(#{version}) must return nil or a %SecantServiceWeb.SystemView{} " <>
                  "with role paths mapped to lists of strings and either a 1-arity " <>
                  "function body or pages, each with a key of its own (a-z, 0-9, - and _), " <>
                  "a title, a 1-arity function body and, if any, a list of role paths as roles, " <>
                  "and nothing else"
              )
            ]

        {:error, message} ->
          [breach.(message)]
      end
    else
      []
    end
  end

  # drawn once here, as it has no assigns: it is on every page of the systems
  defp check_thumbnail(definition, version, breach) do
    with true <- function_exported?(definition, :thumbnail, 1),
         {:ok, draw} when draw != nil <- call(definition, :thumbnail, [version]) do
      case call(__MODULE__, :draw, [draw]) do
        {:ok, svg} when is_binary(svg) ->
          []

        _ ->
          [
            breach.(
              "thumbnail(#{version}) must return nil or a function component without assigns"
            )
          ]
      end
    else
      {:error, message} -> [breach.(message)]
      _none -> []
    end
  end

  @doc false
  def draw(component),
    do:
      %{__changed__: nil}
      |> component.()
      |> Safe.to_iodata()
      |> IO.iodata_to_binary()

  defp view?(nil), do: true

  defp view?(%SecantServiceWeb.SystemView{} = view) do
    body_or_pages?(view) and
      Enum.all?([view.required, view.expected, view.optional, view.commands], &role_paths?/1)
  end

  defp view?(_view), do: false

  defp body_or_pages?(%{body: nil, pages: [_ | _] = pages}) do
    Enum.all?(pages, &page?/1) and pages == Enum.uniq_by(pages, & &1.key)
  end

  defp body_or_pages?(%{body: body, pages: []}), do: is_function(body, 1)
  defp body_or_pages?(_view), do: false

  defp page?(%{key: key, title: title, body: body} = page)
       when is_binary(key) and is_binary(title) do
    roles = Map.get(page, :roles, [])

    Map.keys(page) -- [:key, :title, :roles, :body] == [] and key =~ ~r/\A[a-z0-9_-]+\z/ and
      String.trim(title) != "" and is_function(body, 1) and
      is_list(roles) and Enum.all?(roles, &role_path?/1)
  end

  defp page?(_page), do: false

  defp role_paths?(map) when is_map(map),
    do: Enum.all?(map, fn {role_path, names} -> role_path?(role_path) and strings?(names) end)

  defp role_paths?(_map), do: false

  defp role_path?(path),
    do: is_binary(path) and path |> String.split(".") |> Enum.all?(&(&1 != ""))

  @role_callbacks [required_parameters: 0, card: 0, plot: 0]

  # A role module must be compiled in this build or belong to the service: a
  # module of an earlier build is still loaded for a generation after its
  # file is gone, and would be removed then.
  defp check_role(name, role, modules, breach) do
    prefix = "role #{inspect(name)} (#{inspect(role)}): "

    cond do
      not (Map.has_key?(modules, role) or (foreign?(role) and Code.ensure_loaded?(role))) ->
        [breach.(prefix <> "the module does not exist in the directory or the service")]

      missing = Enum.find(@role_callbacks, fn {f, a} -> not function_exported?(role, f, a) end) ->
        {f, a} = missing
        [breach.(prefix <> "#{f}/#{a} is missing")]

      true ->
        [
          check_value(role, :required_parameters, &strings?/1, "a list of strings"),
          check_value(
            role,
            :card,
            &card?/1,
            "nil or %{body: 1-arity function, shown_parameters: strings}"
          ),
          check_value(role, :plot, &plot?/1, "nil, a LinesPlot or an ArrayPlot")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.map(&breach.(prefix <> &1))
    end
  end

  defp check_value(module, function, valid?, expected) do
    case call(module, function) do
      {:ok, value} -> if valid?.(value), do: nil, else: "#{function}/0 must return #{expected}"
      {:error, message} -> message
    end
  end

  defp strings?(value), do: is_list(value) and Enum.all?(value, &is_binary/1)

  defp card?(nil), do: true

  defp card?(%{body: body, shown_parameters: shown}),
    do: is_function(body, 1) and strings?(shown)

  defp card?(_card), do: false

  defp plot?(nil), do: true
  defp plot?(%LinesPlot{}), do: true
  defp plot?(%ArrayPlot{}), do: true
  defp plot?(_plot), do: false

  defp call(module, function, args \\ []) do
    {:ok, apply(module, function, args)}
  catch
    kind, reason ->
      args = Enum.map_join(args, ", ", &inspect/1)
      {:error, "#{function}(#{args}) failed: " <> Exception.format_banner(kind, reason)}
  end

  ## Rollback

  @doc """
  Makes the loaded code match `active` again after a load that did not
  succeed. `names` are the module names that load reported. With
  `in_memory_before` (`loaded_in_memory/0` taken before the load), every
  module loaded from memory since counts as named too: the compiler may load
  a module without reporting it when a load is cut short, and names it
  produces from code (computed names, `defimpl`, macros) are not in the
  sources.

    * Modules of `active` whose loaded code differs from the kept bytecode are
      loaded again from it.
    * Foreign names whose loaded code is not their object file's are loaded
      again from that file; they are never deleted.
    * Every other name is removed.

  Any module loaded from memory during the load counts, also one defined
  meanwhile in a remote console; it is removed with the load's.
  """
  @spec rollback(t(), [module()], MapSet.t(module()) | nil) :: :ok
  def rollback(active, names, in_memory_before \\ nil) do
    # A compiler worker hands its module to the code server, which loads it
    # in its own process. One call to the code server first lets any load a
    # since-killed worker had already sent finish before the comparisons
    # below, so it cannot land after the rollback. This relies on the code
    # server handling its messages in arrival order, and on loading a module
    # inside its handle_call; a module with an `@on_load` function finishes
    # loading in a process of its own and is not covered.
    _ = :code.root_dir()

    names =
      case in_memory_before do
        nil -> names
        before -> names ++ MapSet.to_list(MapSet.difference(loaded_in_memory(), before))
      end

    for {module, {file, bytecode}} <- active.modules,
        loaded_md5(module) != bytecode_md5(bytecode) do
      reload(module, String.to_charlist(file), bytecode)
    end

    for name <- Enum.uniq(names), not Map.has_key?(active.modules, name) do
      if foreign?(name), do: restore_from_file(name), else: remove(name)
    end

    :ok
  end

  @doc """
  The modules whose loaded code came from memory rather than an object file:
  those compiled from the directory, and a module of the service a load has
  replaced.
  """
  @spec loaded_in_memory() :: MapSet.t(module())
  def loaded_in_memory,
    do: for({module, []} <- :code.all_loaded(), into: MapSet.new(), do: module)

  @doc "Unloads `module` (current and old code)."
  @spec remove(module()) :: :ok
  def remove(module) do
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    :ok
  end

  # Leaves the module as it is when it is loaded from its file already, is
  # not loaded, or has no object file (a preloaded module, which the VM does
  # not let a compile replace).
  defp restore_from_file(module) do
    with {^module, bytecode, file} <- :code.get_object_code(module),
         md5 when not is_nil(md5) <- loaded_md5(module),
         false <- md5 == bytecode_md5(bytecode) do
      reload(module, file, bytecode)
    end

    :ok
  end

  defp reload(module, file, bytecode) do
    :code.purge(module)
    {:module, ^module} = :code.load_binary(module, file, bytecode)
  end

  defp loaded_md5(module) do
    if :code.is_loaded(module), do: module.module_info(:md5)
  end

  defp bytecode_md5(bytecode) do
    {:ok, {_module, md5}} = :beam_lib.md5(bytecode)
    md5
  end

  defp error(message, file, position \\ nil),
    do: %{severity: :error, message: message, file: file, position: position}
end
