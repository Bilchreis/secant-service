defmodule SecantService.Release do
  @moduledoc """
  Used for executing release tasks when run in production without Mix
  installed: database migrations, and checking a directory of system
  definitions.
  """
  alias SecantServiceWeb.Systems.Build
  alias SecantServiceWeb.Systems.Load

  @app :secant_service

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Checks a directory of system definitions the way the running service loads
  it, prints the definitions or the diagnostics and halts with status 0 if it
  loads, 1 if not. Starts nothing. Used by `bin/check_systems`.
  """
  @spec check_systems(Path.t()) :: no_return()
  def check_systems(dir) do
    load_app()

    case systems_check(dir) do
      {:ok, lines} ->
        IO.puts(lines)
        System.halt(0)

      {:error, lines} ->
        IO.puts(:stderr, lines)
        System.halt(1)
    end
  end

  @doc """
  The result of `check_systems/1` without halting: `{:ok, text}` listing the
  definitions and any warnings, or `{:error, text}` with the diagnostics.
  Gives up after `:systems_load_timeout_ms` (60 s) like the service, so a
  file that never finishes compiling fails the check instead of hanging it.
  Meant for a VM that stops afterwards (`bin/check_systems`): nothing is
  rolled back, and at the time limit only the compiling process is killed.
  """
  def systems_check(dir) do
    timeout = Application.get_env(@app, :systems_load_timeout_ms, 60_000)
    # a compile killed at the time limit does not put its options back itself
    options = Build.compiler_options()
    {pid, ref} = spawn_monitor(fn -> exit({:loaded, Build.load(dir)}) end)

    result =
      receive do
        {:DOWN, ^ref, :process, ^pid, {:loaded, result}} ->
          result

        {:DOWN, ^ref, :process, ^pid, reason} ->
          {:error, [check_error("the check crashed: " <> Exception.format_exit(reason))]}
      after
        timeout ->
          Process.exit(pid, :kill)
          Process.demonitor(ref, [:flush])
          {:error, [check_error("the load did not finish within #{timeout} ms")]}
      end

    Build.put_compiler_options(options)
    describe_check(result, dir)
  end

  defp check_error(message), do: %{severity: :error, message: message, file: nil, position: nil}

  defp describe_check(result, dir) do
    case result do
      {:ok, %{definitions: definitions, warnings: warnings}} ->
        listed =
          Enum.map_join(definitions, "\n", fn definition ->
            "  #{inspect(definition)}: #{definition.system()} #{inspect(definition.versions())}"
          end)

        {:ok,
         "#{dir}: #{length(definitions)} system definition(s)\n" <>
           listed <> Load.format_diagnostics(warnings)}

      {:error, diagnostics} ->
        {:error, "#{dir} does not load:" <> Load.format_diagnostics(diagnostics)}
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
