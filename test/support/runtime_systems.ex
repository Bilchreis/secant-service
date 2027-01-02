defmodule SecantServiceWeb.RuntimeSystems do
  @moduledoc """
  Generates and cleans up runtime-loaded system definitions under `RuntimeSystemsTest.*`.

  Tests using this must be `async: false` (loaded modules, persistent_term, and
  compiler options are VM-wide). `gate/1` and `hang/1` report the compiling process to the process registered
  as `:runtime_systems_test`.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias SecantServiceWeb.Systems.Build
  alias SecantServiceWeb.Systems.Load

  @namespace "RuntimeSystemsTest"

  @doc "Registers `:runtime_systems_test` and `on_exit` cleanup; call in `setup`."
  def setup_cleanup do
    options = Build.compiler_options()
    Process.register(self(), :runtime_systems_test)

    on_exit(fn ->
      cleanup()
      Build.put_compiler_options(options)
    end)

    :ok
  end

  @doc "Waits for active loads, unloads `RuntimeSystemsTest.*` modules, and clears the registry term."
  def cleanup do
    wait_for_load()

    for {module, _} <- :code.all_loaded(),
        String.starts_with?(Atom.to_string(module), "Elixir.#{@namespace}.") do
      Build.remove(module)
    end

    :persistent_term.erase(SecantServiceWeb.Systems.registry_key())
    :ok
  end

  # catch load tasks before they register, plus any direct Load process
  defp wait_for_load do
    tasks =
      for pid <- Task.Supervisor.children(SecantService.TaskSupervisor),
          {:dictionary, dictionary} <- [Process.info(pid, :dictionary)],
          dictionary[:"$initial_call"] == {Load, :run, 1} do
        pid
      end

    case Enum.uniq(List.wrap(Process.whereis(Load)) ++ tasks) do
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

  @doc "Runs `Load.run/2` in a task and awaits its result."
  def load(dir, opts \\ []) do
    fn -> Load.run(dir, opts) end
    |> Task.async()
    |> Task.await(:infinity)
  end

  def unique_module(prefix \\ "M"),
    do: Module.concat([@namespace, "#{prefix}#{System.unique_integer([:positive])}"])

  def write(dir, path, source) do
    full = Path.join(dir, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, source)
    full
  end

  @doc """
  Writes a system definition with one role into `dir`, as `<file>.ex` and `<file>/role.ex`. Returns
  `%{definition: module, role: module, file: name}`.

  Options:
    * `:system` (`"PowerSupply"`), `:version` (0), `:role` (`"current"`)
    * `:required`: the role's required parameters (`[]`)
    * `:card`: text of the card's body `<div id="rt-body-<module>">`, or nil for no card (nil)
    * `:plot`: whether the role has a lines plot of `value` (false)
    * `:view`: text of the view's body `<div id="rt-view">`, or nil for no view (nil)
    * `:view_required`: the view's required roles (`%{"current" => ["value"]}`)
    * `:file`, `:definition`, `:role_module`: the file name without `.ex` and the module names (unique)
  """
  def definition(dir, opts \\ []) do
    definition = Keyword.get_lazy(opts, :definition, fn -> unique_module("Def") end)
    role = Keyword.get_lazy(opts, :role_module, fn -> Module.concat(definition, Role) end)
    file = Keyword.get_lazy(opts, :file, fn -> "def#{System.unique_integer([:positive])}" end)

    write(dir, file <> ".ex", definition_source(definition, role, opts))
    write(dir, Path.join(file, "role.ex"), role_source(role, opts))

    %{definition: definition, role: role, file: file}
  end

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
  The source of a module that, while compiling, sends `{:compiling, pid, module}`, waits for `:go`, and then
  defines `f/0` returning `value`, or fails to compile with `fail?`.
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

  @doc "Source for a module that sends `{:compiling, pid, module}` and sleeps forever."
  def hang(module) do
    """
    defmodule #{inspect(module)} do
      send(:runtime_systems_test, {:compiling, self(), __MODULE__})
      Process.sleep(:infinity)
    end
    """
  end

  def plain(module, value),
    do: "defmodule #{inspect(module)}, do: def(f, do: #{inspect(value)})\n"
end
