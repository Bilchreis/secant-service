defmodule SecantServiceWeb.Systems do
  @moduledoc """
  Finds the system definitions (`SecantServiceWeb.SystemDefinition`) and
  matches a node's modules to them.

  ## Finding them

  System definitions come from two places, without registration:

    * the definitions directory (`SECANT_SYSTEMS_DIR`), loaded and reloaded
      by `SecantServiceWeb.Systems.Loader`: every module there that declares
      `@behaviour SecantServiceWeb.SystemDefinition`;
    * the application itself: modules under `SecantServiceWeb.Systems.` that
      declare that behaviour (`discovered/0`).

  Directory definitions are tried first, then the built-in ones, each by
  module name, so a deployment can replace a shipped definition. Two optional
  settings override that:

    * `config :secant_service, :systems, [Mod, …]` uses exactly that list,
      in that order (tests register their test systems this way);
    * `config :secant_service, :disabled_systems, [Mod, …]` leaves those out,
      whichever source they come from.

  The application's module list is read when it is loaded: a running dev
  server finds a newly added built-in system module after a restart (edits to
  an existing one reload as usual).

  ## The registry

  The loaded directory build lives in one `:persistent_term`
  (`registry_key/0`): `%{generation:, definitions:, modules:, retired:}`.
  `generation/0` counts successful loads; pages compare it to re-mount after
  a load (see `SecantService.Topics.system_definitions/0`).

  ## Matching

  A module matches when one of its bindings (`SecantService.Systems`) has a
  configured system's name and one of its versions, that version has a role
  module (`SecantServiceWeb.SystemRole`) for the binding's role, and the
  module has every parameter the role requires. Bindings are tried in their
  order (by local system name), and system definitions in the order above;
  the first full match wins.

  The settings are read at call time, so tests can change them with
  `Application.put_env/3`.
  """

  alias SecantService.Systems
  alias SecantServiceWeb.SystemView

  require Logger

  @type match :: %{system: module(), role: module(), binding: SecantService.Systems.Binding.t()}

  @namespace "Elixir.SecantServiceWeb.Systems."

  @doc """
  The system definitions in use: listed, or the directory's followed by the
  built-in ones, without the disabled ones.
  """
  def configured do
    disabled = Application.get_env(:secant_service, :disabled_systems, [])

    systems =
      case Application.get_env(:secant_service, :systems) do
        listed when is_list(listed) -> listed
        _ -> loaded().definitions ++ discovered()
      end

    Enum.reject(systems, &(&1 in disabled))
  end

  @empty %{generation: 0, definitions: [], modules: %{}, retired: []}

  @doc false
  def registry_key, do: {__MODULE__, :loaded}

  @doc """
  The loaded directory build: `%{generation:, definitions:, modules:,
  retired:}`, with `modules` as `%{module => {file, bytecode}}`. Generation 0
  and nothing loaded before the first successful load.
  """
  def loaded, do: :persistent_term.get(registry_key(), @empty)

  @doc "The number of successful directory loads so far (0 before the first)."
  def generation, do: loaded().generation

  @doc """
  The system definitions under `SecantServiceWeb.Systems.`, by module name:
  the application's modules there that declare the
  `SecantServiceWeb.SystemDefinition` behaviour.
  """
  def discovered do
    key = {__MODULE__, :discovered}

    case :persistent_term.get(key, :miss) do
      :miss ->
        mods =
          (Application.spec(:secant_service, :modules) || [])
          |> Enum.filter(
            &(String.starts_with?(Atom.to_string(&1), @namespace) and definition?(&1))
          )
          |> Enum.sort()

        :persistent_term.put(key, mods)
        mods

      mods ->
        mods
    end
  end

  @doc "Whether `module` is a system definition: it declares the behaviour."
  def definition?(module) do
    Code.ensure_loaded?(module) and
      module.module_info(:attributes)
      |> Keyword.get_values(:behaviour)
      |> List.flatten()
      |> Enum.member?(SecantServiceWeb.SystemDefinition)
  end

  @doc """
  The matched modules of `node`, as `%{module_name => match}`. `bindings`
  defaults to `SecantService.Systems.bindings(node)`.
  """
  def matches(node, bindings \\ nil) do
    bindings = bindings || Systems.bindings(node)

    case configured() do
      [] ->
        %{}

      systems ->
        modules = Map.new(node.modules || [], &{&1.name, &1})

        for {name, module_bindings} <- bindings,
            module = Map.get(modules, name),
            module != nil,
            match = match(module, module_bindings, systems),
            match != nil,
            into: %{},
            do: {name, match}
    end
  end

  @doc """
  The `{module_name, parameter_name}` pairs that matched cards show, which
  must reach the card's displays live.
  """
  def shown_parameters(matches) do
    for {module_name, match} <- matches,
        %{shown_parameters: names} <- [card(match)],
        name <- names,
        into: MapSet.new(),
        do: {module_name, name}
  end

  @doc "The custom card of a match, or nil."
  def card(nil), do: nil
  def card(%{role: role}), do: role.card()

  @doc "The custom module plot of a match, or nil."
  def plot(nil), do: nil
  def plot(%{role: role}), do: role.plot()

  @typedoc """
  A system entry of a node matched to a view (`views/1`): the definition and
  version that give it, the modules of its declared roles, what the view
  reads and may run on each, and the plot of each role. `absent` has the
  declared roles that lead to no module, by their level, and `nodes` the node
  of each role, which only a distributed system has.
  """
  @type view_match :: %{
          local_name: String.t(),
          system: String.t(),
          version: non_neg_integer(),
          description: String.t() | nil,
          definition: module(),
          modules: %{String.t() => struct()},
          reads: %{String.t() => [String.t()]},
          commands: %{String.t() => [String.t()]},
          plots: %{String.t() => struct() | nil},
          absent: %{String.t() => :expected | :optional},
          nodes: %{String.t() => map()}
        }

  @doc """
  The `systems` entries of `node` (subsystems included) that match a view, as
  `%{local_name => view_match}`.

  An entry matches the first definition in use (`configured/0` order) that
  has its system name, handles its version, gives a view for it, and whose
  required roles all resolve (`SecantService.Systems.resolve/3`) to modules
  with every required parameter. A match never carries the view's bodies:
  the live and the historical view fetch them with `view_pages/1` when they load, and re-mount on a
  definitions load, so they always run the current code.

  Never raises: a definition that raises while matching counts as no match.
  """
  def views(node) do
    node
    |> view_matches(fn _entry -> true end)
    |> Map.new(&{&1.local_name, &1})
  end

  @doc """
  The view match of the entry `local_name` of `node`, as `views/1` gives
  it, or nil; matches only that entry.
  """
  def view(node, local_name) do
    node
    |> view_matches(&(&1.local_name == local_name))
    # as in views/1, where a later entry of the same name wins
    |> List.last()
  end

  defp view_matches(node, wanted?) do
    case configured() do
      [] ->
        []

      systems ->
        modules = Map.new(node.modules || [], &{&1.name, &1})

        for entry <- Systems.entries(node),
            wanted?.(entry),
            match = Enum.find_value(systems, &view_match(&1, entry, node, modules, systems)),
            match != nil,
            do: match
    end
  end

  @doc """
  The pages of a view match's view (`SecantServiceWeb.SystemView.Pages`), one
  for a view with a body, fetched from its definition now, or nil when the
  definition no longer gives a view for the version.
  """
  def view_pages(%{definition: definition, version: version}) do
    case safely(fn -> definition.view(version) end) do
      {:ok, %SystemView{} = view} -> SystemView.Pages.of(view)
      _ -> nil
    end
  end

  @doc """
  The function component that draws a small picture of the systems of a
  definition's version (`c:SecantServiceWeb.SystemDefinition.thumbnail/1`),
  or nil when it gives none.
  """
  def thumbnail({definition, version}) do
    with true <- Code.ensure_loaded?(definition) and function_exported?(definition, :thumbnail, 1),
         {:ok, draw} when is_function(draw, 1) <- safely(fn -> definition.thumbnail(version) end) do
      draw
    else
      _ -> nil
    end
  end

  def thumbnail(nil), do: nil

  defp view_match(definition, entry, node, modules, systems) do
    case safely(fn -> matching_view(definition, entry) end) do
      {:ok, %SystemView{} = view} ->
        case safely(fn -> resolve_view(view, definition, entry, node, modules, systems) end) do
          {:ok, match} -> match
          _ -> nil
        end

      {:ok, nil} ->
        nil

      # not a view: the directory's checks refuse this, but a load can run
      # the candidate code before they do
      {:ok, other} ->
        Logger.warning(
          "System definition #{inspect(definition)} returned #{inspect(other, limit: 5)} " <>
            "from view/1 for #{entry.local_name}"
        )

        nil

      {:error, error} ->
        Logger.warning(
          "System definition #{inspect(definition)} raised while matching " <>
            "#{entry.local_name}: #{error}"
        )

        nil
    end
  end

  @doc """
  Whether a definition in use gives a view for systems with the name and
  version of `entry`, whatever modules they have.
  """
  def view_for?(%{system: _, version: _} = entry),
    do: Enum.any?(configured(), &(declared_view(&1, entry) != nil))

  defp matching_view(definition, entry) do
    if view?(definition) and definition.system() == entry.system and
         entry.version in definition.versions(),
       do: definition.view(entry.version)
  end

  defp view?(definition),
    do: Code.ensure_loaded?(definition) and function_exported?(definition, :view, 1)

  # nil unless every required role resolves to a module with every required
  # parameter
  defp resolve_view(view, definition, entry, node, modules, systems) do
    resolve = fn role_path ->
      case Systems.resolve(node, entry.local_name, role_path) do
        {:module, name} -> Map.get(modules, name)
        _ -> nil
      end
    end

    required =
      Enum.reduce_while(view.required, %{}, fn {role_path, params}, acc ->
        module = resolve.(role_path)

        if module && Enum.all?(params, &(&1 in param_names(module))),
          do: {:cont, Map.put(acc, role_path, {module, params})},
          else: {:halt, nil}
      end)

    if required do
      optional =
        for {role_path, params} <- SystemView.unrequired(view),
            {module, _} = Map.get(required, role_path) || {resolve.(role_path), []},
            module != nil,
            into: %{},
            do: {role_path, {module, Enum.filter(params, &(&1 in param_names(module)))}}

      commands =
        for {role_path, names} <- view.commands,
            {module, _} =
              Map.get(required, role_path) || Map.get(optional, role_path) ||
                {resolve.(role_path), []},
            module != nil,
            into: %{},
            do: {role_path, Enum.filter(names, &(&1 in command_names(module)))}

      roles =
        Map.merge(optional, required, fn _role, {module, opt}, {_module, req} ->
          {module, Enum.uniq(req ++ opt)}
        end)

      modules_by_role =
        roles
        |> Map.new(fn {role_path, {module, _}} -> {role_path, module} end)
        |> Map.merge(
          for {role_path, _} <- commands,
              module = resolve.(role_path),
              module != nil,
              into: %{},
              do: {role_path, module}
        )

      %{
        local_name: entry.local_name,
        system: entry.system,
        version: entry.version,
        description: entry.description,
        definition: definition,
        modules: modules_by_role,
        reads: Map.new(roles, fn {role_path, {_module, params}} -> {role_path, params} end),
        commands: commands,
        plots:
          Map.new(modules_by_role, fn {role_path, module} ->
            {role_path, role_plot(node, entry, role_path, module, systems)}
          end),
        absent: absent(view, modules_by_role),
        nodes: %{}
      }
    end
  end

  # the declared roles without a module, by their level
  defp absent(view, modules) do
    for declared <- [view.expected, view.optional, view.commands],
        {role_path, _names} <- declared,
        not is_map_key(modules, role_path),
        into: %{},
        do: {role_path, SystemView.level(view, role_path)}
  end

  @doc """
  What the entry `local_name` of `node` lacks for a view, when it matches
  none: `[{role_path, parameters}]` for each required role, with the required
  parameters its module does not have, or `:absent` when it leads to no
  module. `nil` when it lacks nothing, or no definition gives a view for its
  name and version.
  """
  def lacking(node, local_name) do
    with %{} = entry <- Enum.find(Systems.entries(node), &(&1.local_name == local_name)),
         %SystemView{} = view <- Enum.find_value(configured(), &declared_view(&1, entry)) do
      modules = Map.new(node.modules || [], &{&1.name, &1})

      lacking =
        for {role_path, params} <- Enum.sort_by(view.required, &Systems.natural_key(elem(&1, 0))),
            lacks = lacks(node, local_name, role_path, params, modules),
            lacks != [],
            do: {role_path, lacks}

      # nothing: the view fails for another reason
      if lacking != [], do: lacking
    else
      _ -> nil
    end
  end

  defp declared_view(definition, entry) do
    case safely(fn -> matching_view(definition, entry) end) do
      {:ok, %SystemView{} = view} -> view
      _ -> nil
    end
  end

  defp lacks(node, local_name, role_path, params, modules) do
    with {:module, name} <- Systems.resolve(node, local_name, role_path),
         %{} = module <- modules[name] do
      params -- param_names(module)
    else
      _ -> :absent
    end
  end

  # The plot of the role definition that `role_path` reaches: the last role
  # of the path, in the entry it belongs to, matched as the dashboard matches
  # a module (`role_match/3`).
  defp role_plot(node, entry, role_path, module, systems) do
    {prefix, [role]} = role_path |> String.split(".") |> Enum.split(-1)

    owner =
      case prefix do
        [] ->
          entry

        _ ->
          case Systems.resolve(node, entry.local_name, Enum.join(prefix, ".")) do
            {:system, name} -> Enum.find(Systems.entries(node), &(&1.local_name == name))
            _ -> nil
          end
      end

    with %{system: system, version: version} <- owner do
      binding = %{system: system, version: version, role: role}
      params = MapSet.new(param_names(module))

      # the first definition that matches the role decides, as on the
      # dashboard, even when its role gives no plot
      with %{role: role_module} <-
             Enum.find_value(systems, fn definition ->
               case safely(fn -> role_match(definition, binding, params) end) do
                 {:ok, match} -> match
                 _ -> nil
               end
             end),
           {:ok, plot} <- safely(fn -> role_module.plot() end) do
        plot
      else
        _ -> nil
      end
    end
  end

  defp param_names(module), do: Enum.map(module.parameters || [], & &1.name)
  defp command_names(module), do: Enum.map(module.commands || [], & &1.name)

  defp safely(fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, Exception.message(error)}
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason)}
  end

  defp match(module, bindings, systems) do
    params = MapSet.new(module.parameters || [], & &1.name)

    Enum.find_value(bindings, fn binding ->
      Enum.find_value(systems, &role_match(&1, binding, params))
    end)
  end

  defp role_match(system, binding, params) do
    with true <- system.system() == binding.system,
         true <- binding.version in system.versions(),
         role when not is_nil(role) <- Map.get(system.roles(binding.version), binding.role),
         true <- Enum.all?(role.required_parameters(), &MapSet.member?(params, &1)) do
      %{system: system, role: role, binding: binding}
    else
      _ -> nil
    end
  end
end
