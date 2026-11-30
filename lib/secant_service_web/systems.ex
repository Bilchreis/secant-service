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
    (Application.spec(:secant_service, :modules) || [])
    |> Enum.filter(&(String.starts_with?(Atom.to_string(&1), @namespace) and definition?(&1)))
    |> Enum.sort()
  end

  defp definition?(module) do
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
