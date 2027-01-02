defmodule SecantServiceWeb.Systems.Load do
  @moduledoc """
  One load of the definitions directory, from start to commit or rollback. It
  does not depend on the process that asked for it staying alive.

  Two loads never run at once: each registers under this module's name, and
  waits while another one has it. A successful build is stored in the registry
  (`SecantServiceWeb.Systems.loaded/0`) and broadcast as
  `{:system_definitions, generation}`. A failed one, or one that takes too long,
  is rolled back to the active build.

  The modules that a build no longer has are deleted only by the load after it.
  """

  require Logger

  alias SecantService.Topics
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.Systems.Build

  @max_logged 20

  @type result ::
          {:ok, %{generation: pos_integer(), definitions: [module()], warnings: list()}}
          | {:error, [Build.diagnostic()]}

  @doc """
  Loads `dir`, and logs the outcome. Gives up after `:timeout` ms (default:
  `:systems_load_timeout_ms`, 60 s).
  """
  @spec run(Path.t(), keyword()) :: result()
  def run(dir, opts \\ []) do
    timeout =
      Keyword.get_lazy(opts, :timeout, fn ->
        Application.get_env(:secant_service, :systems_load_timeout_ms, 60_000)
      end)

    register()

    try do
      active = Systems.loaded()
      options = Build.compiler_options()
      in_memory = Build.loaded_in_memory()

      result =
        try do
          case build(dir, timeout) do
            {{:ok, build}, _names} ->
              {:ok, commit(active, build)}

            {{:error, diagnostics}, names} ->
              Build.rollback(active, names, in_memory)
              {:error, diagnostics}
          end
        after
          Build.put_compiler_options(options)
        end

      log(dir, result)
      result
    after
      Process.unregister(__MODULE__)
    end
  end

  defp register do
    case Process.whereis(__MODULE__) do
      nil ->
        try_register()

      pid ->
        ref = Process.monitor(pid)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> register()
        end
    end
  end

  defp try_register do
    Process.register(self(), __MODULE__)
  rescue
    # Taken between the lookup and the registration. Anything else (the caller
    # already has a name) is a programming error.
    error in ArgumentError ->
      if Process.whereis(__MODULE__), do: register(), else: reraise(error, __STACKTRACE__)
  end

  defp build(dir, timeout) do
    parent = self()
    key = make_ref()
    report = fn names -> send(parent, {key, :names, names}) end

    {child, ref} =
      spawn_monitor(fn -> send(parent, {key, :result, Build.load(dir, report)}) end)

    deadline = System.monotonic_time(:millisecond) + timeout
    await(%{key: key, child: child, ref: ref, deadline: deadline, timeout: timeout}, [], nil)
  end

  defp await(%{key: key, child: child, ref: ref} = load, names, result) do
    remaining = max(load.deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^key, :names, more} ->
        await(load, more ++ names, result)

      {^key, :result, result} ->
        await(load, names, result)

      {:DOWN, ^ref, :process, ^child, reason} ->
        kill_tree(child)

        {result || {:error, [error("the load crashed: " <> Exception.format_exit(reason))]},
         collect_names(key, names)}
    after
      remaining ->
        kill_tree(child)
        Process.demonitor(ref, [:flush])
        message = "the load did not finish within #{load.timeout} ms"
        {{:error, [error(message)]}, collect_names(key, names)}
    end
  end

  defp collect_names(key, names) do
    receive do
      {^key, :names, more} -> collect_names(key, more ++ names)
      {^key, :result, _} -> collect_names(key, names)
    after
      0 -> names
    end
  end

  defp error(message), do: %{severity: :error, message: message, file: nil, position: nil}

  # Kills `root` and every process descended from it, again until none is left,
  # so that a worker spawned meanwhile cannot load a module afterwards.
  defp kill_tree(root) do
    case Enum.filter([root | descendants(root)], &Process.alive?/1) do
      [] ->
        :ok

      pids ->
        refs =
          for pid <- pids do
            ref = Process.monitor(pid)
            Process.exit(pid, :kill)
            ref
          end

        for ref <- refs do
          receive do
            {:DOWN, ^ref, :process, _, _} -> :ok
          end
        end

        kill_tree(root)
    end
  end

  defp descendants(root) do
    children =
      Process.list()
      |> Enum.flat_map(fn pid ->
        case Process.info(pid, :parent) do
          {:parent, parent} when is_pid(parent) -> [{parent, pid}]
          _ -> []
        end
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    descend([root], children, [])
  end

  defp descend([], _children, acc), do: acc

  defp descend([pid | rest], children, acc) do
    kids = Map.get(children, pid, [])
    descend(kids ++ rest, children, kids ++ acc)
  end

  defp commit(active, build) do
    for module <- active.retired, not Map.has_key?(build.modules, module) do
      Build.remove(module)
    end

    generation = active.generation + 1

    :persistent_term.put(Systems.registry_key(), %{
      generation: generation,
      definitions: build.definitions,
      modules: build.modules,
      retired: Map.keys(active.modules) -- Map.keys(build.modules)
    })

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      Topics.system_definitions(),
      {:system_definitions, generation}
    )

    %{generation: generation, definitions: build.definitions, warnings: build.warnings}
  end

  defp log(dir, {:ok, %{generation: generation, definitions: definitions, warnings: warnings}}) do
    level = if warnings == [], do: :info, else: :warning

    Logger.log(
      level,
      "System definitions loaded from #{dir} (generation #{generation}): " <>
        "#{length(definitions)} definition(s)" <> format_diagnostics(warnings)
    )
  end

  defp log(dir, {:error, diagnostics}) do
    Logger.error(
      "System definitions from #{dir} failed to load; the previous ones stay in use" <>
        format_diagnostics(diagnostics)
    )
  end

  @doc false
  def format_diagnostics([]), do: ""

  def format_diagnostics(diagnostics) do
    shown = Enum.take(diagnostics, @max_logged)
    more = length(diagnostics) - length(shown)

    lines = Enum.map(shown, &("\n  " <> format_diagnostic(&1)))
    Enum.join(lines) <> if(more > 0, do: "\n  … and #{more} more", else: "")
  end

  def format_diagnostic(%{severity: severity, message: message, file: file, position: position}) do
    location =
      case {file, position} do
        {nil, _} -> ""
        {file, {line, column}} when is_integer(line) -> "#{file}:#{line}:#{column}: "
        {file, line} when is_integer(line) and line > 0 -> "#{file}:#{line}: "
        {file, _} -> "#{file}: "
      end

    "#{location}#{severity}: #{String.trim(message)}"
  end
end
