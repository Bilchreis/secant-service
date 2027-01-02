defmodule SecantServiceWeb.Systems.Build do
  @moduledoc """
  Compiles a directory of system definition sources into the running VM, checks
  them, and undoes a load that did not succeed.

  The compiler puts each module into effect as soon as it has compiled, also
  when a later file fails. So a load that does not return `{:ok, build}` must be
  followed by `rollback/3`.
  """

  alias Phoenix.HTML.Safe
  alias SecantService.PlotDB.ArrayPlot
  alias SecantService.PlotDB.LinesPlot
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.Systems.CompileOrder

  @typedoc "`file` is relative to the directory."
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

  @spec empty() :: t()
  def empty, do: %{modules: %{}, definitions: [], warnings: []}

  @doc """
  Loads every `.ex` file below `dir`, replacing modules of the same name.
  `report` is called with lists of module names as they become known: first
  those read from the sources, then each compiled module.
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

  defp scan(dir) do
    if File.dir?(dir) do
      {:ok, dir |> Path.join("**/*.ex") |> Path.wildcard() |> Enum.sort()}
    else
      {:error, [error("directory #{dir} does not exist", nil)]}
    end
  end

  defp parse(dir, files) do
    parsed = Enum.map(files, &parse_file(dir, &1))

    case for {:error, diagnostic} <- parsed, do: diagnostic do
      [] -> check_names(for {:ok, file, ast, names} <- parsed, do: {file, ast, names})
      errors -> {:error, errors}
    end
  end

  # The files are those of the definitions directory, which only the environment
  # names.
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

  # Compiling the directory's sources creates these atoms anyway.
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
  Whether `module` belongs to the service, a dependency or the VM, and not to the
  directory.
  """
  @spec foreign?(module()) :: boolean()
  def foreign?(module) do
    :code.where_is_file(String.to_charlist(Atom.to_string(module) <> ".beam")) != :non_existing or
      module in :erlang.pre_loaded()
  end

  # These hold for the whole VM, so they are set only for the compile. The check
  # for stale calls reads the abstract code, and `mix test` turns debug info off.
  @compile_options [ignore_module_conflict: true, debug_info: true]

  @spec compiler_options() :: keyword()
  def compiler_options,
    do: for({key, _} <- @compile_options, do: {key, Code.get_compiler_option(key)})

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

  # A module left over from an earlier build is still loaded, so the compiler
  # does not warn of a call to it, which starts to fail when the module is
  # removed one load later.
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

  # The modules `bytecode` calls or captures, from two sources as each misses
  # something: the import table lacks captures (`&M.f/1`, literals since
  # OTP 23), the abstract code `apply/3` with a literal module (turned into a
  # call later).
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

  defp remote_modules({:remote, _, {:atom, _, module}, function}, acc),
    do: remote_modules(function, MapSet.put(acc, module))

  defp remote_modules({:function, {:atom, _, module}, _function, _arity}, acc),
    do: MapSet.put(acc, module)

  defp remote_modules(form, acc) when is_tuple(form),
    do: form |> Tuple.to_list() |> remote_modules(acc)

  defp remote_modules(forms, acc) when is_list(forms),
    do: Enum.reduce(forms, acc, &remote_modules/2)

  defp remote_modules(_leaf, acc), do: acc

  defp definitions(modules) do
    modules
    |> Map.keys()
    |> Enum.filter(&Systems.definition?/1)
    |> Enum.sort()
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

  # Drawn once here, as an error in it would break every page with systems.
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

  # A role module of an earlier build may still be loaded although its file is
  # gone, so being loaded is not enough.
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

  @doc """
  Makes the loaded code match `active` again after a load that did not succeed:
  its modules are loaded again from the kept bytecode, foreign ones from their
  object files, and all others that the load brought are removed.

  `names` are the module names that the load reported. The compiler may also
  load modules without a report when it is cut short, and ones with names that
  are not in the sources (computed names, `defimpl`, macros). With
  `in_memory_before`, `loaded_in_memory/0` from before the load, every module
  loaded from memory since counts as well, also one defined meanwhile in a
  remote console.
  """
  @spec rollback(t(), [module()], MapSet.t(module()) | nil) :: :ok
  def rollback(active, names, in_memory_before \\ nil) do
    # The code server loads modules for the compiler's workers. A call to it, as
    # it handles its messages in order, lets what a worker sent before it was
    # killed finish first, so that it cannot land after the rollback. A module
    # with an `@on_load` function loads in a process of its own and is not
    # covered.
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

  @doc "The modules whose loaded code came from memory rather than an object file."
  @spec loaded_in_memory() :: MapSet.t(module())
  def loaded_in_memory,
    do: for({module, []} <- :code.all_loaded(), into: MapSet.new(), do: module)

  @spec remove(module()) :: :ok
  def remove(module) do
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    :ok
  end

  # Does nothing for a module that is not loaded, or has no object file: a preloaded
  # one, which the VM does not let a compile replace.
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
