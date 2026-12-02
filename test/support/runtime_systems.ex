defmodule SecantServiceWeb.RuntimeSystems do
  @moduledoc """
  Writes system definition sources into a directory for the tests of
  runtime-loaded definitions, and cleans up what those tests loaded.

  Every module the helpers write is named under `RuntimeSystemsTest.`, so
  `cleanup/0` can find and unload them. Tests using this are `async: false`:
  loaded modules, the registry term and the compiler option are VM-wide.

  Files that block while compiling (`gate/1`, `hang/1`) report their compiling
  process to the process registered as `:runtime_systems_test`.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias SecantServiceWeb.Systems.Build

  @namespace "RuntimeSystemsTest"

  @doc """
  Registers the cleanup of everything a test loads: call it in `setup`.
  Also registers the test process as `:runtime_systems_test`.
  """
  def setup_cleanup do
    options = Build.compiler_options()
    Process.register(self(), :runtime_systems_test)

    on_exit(fn ->
      cleanup()
      Build.put_compiler_options(options)
    end)

    :ok
  end

  @doc """
  Waits for a running load process, unloads every module under the test
  namespace and erases the registry term.
  """
  def cleanup do
    wait_for_load()

    for {module, _} <- :code.all_loaded(),
        String.starts_with?(Atom.to_string(module), "Elixir.#{@namespace}.") do
      Build.remove(module)
    end

    :persistent_term.erase(SecantServiceWeb.Systems.registry_key())
    :ok
  end

  # every load task, registered yet or not (a loader stopped by the test may
  # just have started one), and loads run directly
  defp wait_for_load do
    tasks =
      for pid <- Task.Supervisor.children(SecantService.TaskSupervisor),
          {:dictionary, dictionary} <- [Process.info(pid, :dictionary)],
          dictionary[:"$initial_call"] == {SecantServiceWeb.Systems.Load, :run, 1} do
        pid
      end

    case Enum.uniq(List.wrap(Process.whereis(SecantServiceWeb.Systems.Load)) ++ tasks) do
      [] ->
        :ok

      pids ->
        for pid <- pids do
          ref = Process.monitor(pid)

          receive do
            {:DOWN, ^ref, :process, ^pid, _} -> :ok
          end
        end

        wait_for_load()
    end
  end

  @doc """
  Runs one load of `dir` (`SecantServiceWeb.Systems.Load.run/2`) in a task,
  as the loader does, and returns its result.
  """
  def load(dir, opts \\ []) do
    fn -> SecantServiceWeb.Systems.Load.run(dir, opts) end
    |> Task.async()
    |> Task.await(:infinity)
  end

  @doc "A module name under the test namespace, unique per call: `RuntimeSystemsTest.<prefix>N`."
  def unique_module(prefix \\ "M"),
    do: Module.concat([@namespace, "#{prefix}#{System.unique_integer([:positive])}"])

  @doc "Writes `source` to `path` below `dir`, creating subdirectories. Returns the path."
  def write(dir, path, source) do
    full = Path.join(dir, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, source)
    full
  end

  @doc """
  Writes a system definition with one role into `dir`, as `<file>.ex` (the
  definition) and `<file>/role.ex` (the role). Returns
  `%{definition: module, role: module, file: path}`.

  Options:
    * `:system` (`"PowerSupply"`), `:version` (0), `:role` (`"current"`)
    * `:required`: the role's required parameters (`[]`)
    * `:card`: text the card body shows, or nil for no card (nil); the body
      is `<div id="rt-body-<module>">text</div>`
    * `:plot`: whether the role has a lines plot of `value` (false)
    * `:view`: text a view body shows, or nil for no view (nil); the body is
      `<div id="rt-view">text</div>`
    * `:view_required`: the view's required roles (`%{"current" => ["value"]}`)
    * `:file`: the file name without `.ex` (unique)
    * `:definition`, `:role_module`: the module names (unique)
  """
  def definition(dir, opts \\ []) do
    definition = Keyword.get_lazy(opts, :definition, fn -> unique_module("Def") end)
    role = Keyword.get_lazy(opts, :role_module, fn -> Module.concat(definition, Role) end)
    file = Keyword.get_lazy(opts, :file, fn -> "def#{System.unique_integer([:positive])}" end)

    write(dir, file <> ".ex", definition_source(definition, role, opts))
    write(dir, Path.join(file, "role.ex"), role_source(role, opts))

    %{definition: definition, role: role, file: file}
  end

  @doc "The source of a system definition `module` with one role module `role`."
  def definition_source(module, role, opts \\ []) do
    view =
      case Keyword.get(opts, :view) do
        nil ->
          ""

        text ->
          required = Keyword.get(opts, :view_required, %{"current" => ["value"]})

          """

            use Phoenix.Component

            def view(_version) do
              %SecantServiceWeb.SystemView{required: #{inspect(required)}, body: &view_body/1}
            end

            def view_body(assigns) do
              ~H\"\"\"
              <div id="rt-view">#{text}</div>
              \"\"\"
            end
          """
      end

    """
    defmodule #{inspect(module)} do
      @behaviour SecantServiceWeb.SystemDefinition

      def system, do: #{inspect(Keyword.get(opts, :system, "PowerSupply"))}
      def versions, do: [#{Keyword.get(opts, :version, 0)}]
      def roles(_version), do: %{#{inspect(Keyword.get(opts, :role, "current"))} => #{inspect(role)}}
    #{view}end
    """
  end

  @doc "The source of a role module `module` (options as in `definition/2`)."
  def role_source(module, opts \\ []) do
    card = Keyword.get(opts, :card)

    card_fun =
      if card,
        do: ~s(%{body: &body/1, shown_parameters: ["value"]}),
        else: "nil"

    plot_fun =
      if Keyword.get(opts, :plot, false),
        do:
          "%SecantService.PlotDB.LinesPlot{traces: [%SecantService.PlotDB.Trace{param: \"value\"}]}",
        else: "nil"

    body =
      if card do
        """

          def body(assigns) do
            ~H\"\"\"
            <div id={"rt-body-" <> @module.name}>#{card}</div>
            \"\"\"
          end
        """
      else
        ""
      end

    """
    defmodule #{inspect(module)} do
      @behaviour SecantServiceWeb.SystemRole
      use Phoenix.Component

      def required_parameters, do: #{inspect(Keyword.get(opts, :required, []))}
      def card, do: #{card_fun}
      def plot, do: #{plot_fun}
    #{body}end
    """
  end

  @doc """
  The source of a module that, while compiling, tells `:runtime_systems_test`
  `{:compiling, pid, module}` and waits for `:go`, then defines `f/0`
  returning `value`, or fails to compile when `fail?`.
  """
  def gate(module, value \\ :gated, fail? \\ false) do
    tail = if fail?, do: "def f, do: undefined_variable", else: "def f, do: #{inspect(value)}"

    """
    defmodule #{inspect(module)} do
      send(:runtime_systems_test, {:compiling, self(), __MODULE__})

      receive do
        :go -> :ok
      end

      #{tail}
    end
    """
  end

  @doc """
  The source of a module that, while compiling, tells `:runtime_systems_test`
  `{:compiling, pid, module}` and then never finishes.
  """
  def hang(module) do
    """
    defmodule #{inspect(module)} do
      send(:runtime_systems_test, {:compiling, self(), __MODULE__})
      Process.sleep(:infinity)
    end
    """
  end

  @doc "The source of a plain module `module` with `f/0` returning `value`."
  def plain(module, value),
    do: "defmodule #{inspect(module)}, do: def(f, do: #{inspect(value)})\n"
end
