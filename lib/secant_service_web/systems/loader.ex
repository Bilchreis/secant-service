defmodule SecantServiceWeb.Systems.Loader do
  @moduledoc """
  Watches the definitions directory (`SECANT_SYSTEMS_DIR`) and decides when to
  load it. Each load runs as a `SecantServiceWeb.Systems.Load` task under
  `SecantService.TaskSupervisor`, so a load ends in a commit or a rollback
  even if this process dies meanwhile.

  ## When a load runs

    * once when the loader starts, without delaying the start;
    * when the directory has changed and then stayed the same for one scan.
      The directory is scanned every `:systems_poll_ms` (2 s) for each `.ex`
      file's path, modification time and content; a copy in progress is
      therefore not loaded halfway unless it pauses for longer than a scan.
      Replace the directory in one step where you can;
    * on `reload/0`.

  A directory that failed to load is not loaded or logged again until it
  changes. No scan runs while a load is in flight.

  ## Finding out what happened

  Every load is logged once. `status/0` returns the directory, the
  generation, the definitions in use and the last attempt, also through the
  release:

      bin/secant_service rpc 'IO.inspect(SecantServiceWeb.Systems.Loader.status())'

  ## Trust

  Code in the directory runs inside the service with all its privileges:
  whoever can write to the directory can run code on the server. Mount it
  read-only. The directory is named by the environment only; no request,
  form or node message reaches the loader, and `reload/0` takes no
  arguments. Compiler messages, which quote source lines, go to the log
  only. The checks of a load guard against mistakes, not a hostile author.

  ## Supervision

  `supervisor_spec/1` is a small supervisor of its own (3 restarts in 5 s)
  that the application starts only when a directory is set, and never
  restarts: a crash-looping loader stops watching the directory but cannot
  restart the application and its node connections. The definitions loaded
  so far stay in use; restart the service to watch again.
  """

  use GenServer

  require Logger

  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.Systems.Load

  @supervisor SecantServiceWeb.Systems.LoaderSupervisor

  @type status :: %{
          dir: String.t() | nil,
          generation: non_neg_integer(),
          definitions: [module()],
          last:
            nil
            | :unknown
            | %{at: DateTime.t(), outcome: :ok | :error, diagnostics: list()}
        }

  @doc """
  The child spec of the loader's own supervisor (`:one_for_one`, 3 restarts
  in 5 s), started `:temporary`. `opts` go to the loader (`:dir`,
  `:poll_ms`).
  """
  def supervisor_spec(opts \\ []) do
    %{
      id: @supervisor,
      type: :supervisor,
      restart: :temporary,
      start:
        {Supervisor, :start_link,
         [
           [{__MODULE__, opts}],
           [strategy: :one_for_one, max_restarts: 3, max_seconds: 5, name: @supervisor]
         ]}
    }
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Loads the directory whether it changed or not, and returns the result of
  the load that covers this call: `{:ok, generation}` or
  `{:error, diagnostics}`. A call arriving during a load is covered by one
  more load after it. Exits when the loader is not running.
  """
  @spec reload() :: {:ok, pos_integer()} | {:error, list()}
  def reload, do: GenServer.call(__MODULE__, :reload, :infinity)

  @doc """
  The directory, generation, definitions in use and the last attempt
  (`nil` before the first one has ended). When the loader is not running,
  answers from the registry, with the last attempt `:unknown`.
  """
  @spec status() :: status()
  def status do
    GenServer.call(__MODULE__, :status)
  catch
    :exit, _reason -> status(Application.get_env(:secant_service, :systems_dir), :unknown)
  end

  defp status(dir, last) do
    %{generation: generation, definitions: definitions} = Systems.loaded()
    %{dir: dir, generation: generation, definitions: definitions, last: last}
  end

  ## Server

  @impl true
  def init(opts) do
    state = %{
      dir:
        Keyword.get_lazy(opts, :dir, fn -> Application.get_env(:secant_service, :systems_dir) end),
      poll_ms:
        Keyword.get_lazy(opts, :poll_ms, fn ->
          Application.get_env(:secant_service, :systems_poll_ms, 2_000)
        end),
      # fingerprint of the previous scan and of the last load started
      scanned: nil,
      attempted: nil,
      task: nil,
      # callers of reload/0 the running load answers, and those waiting for the next one
      covering: [],
      waiting: [],
      last: nil
    }

    {:ok, state, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state) do
    schedule(state)
    {:noreply, start_load(state, [])}
  end

  @impl true
  def handle_call(:reload, from, %{task: nil} = state),
    do: {:noreply, start_load(state, [from])}

  def handle_call(:reload, from, state),
    do: {:noreply, %{state | waiting: [from | state.waiting]}}

  def handle_call(:status, _from, state), do: {:reply, status(state.dir, state.last), state}

  @impl true
  def handle_info(:poll, state) do
    schedule(state)
    {:noreply, poll(state)}
  end

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %Task{ref: ref}} = state) do
    message = "the load process crashed: " <> Exception.format_exit(reason)
    Logger.error("System definitions from #{state.dir} failed to load: " <> message)

    {:noreply,
     finish(state, {:error, [%{severity: :error, message: message, file: nil, position: nil}]})}
  end

  # the reply of a load this loader no longer waits for
  def handle_info(_message, state), do: {:noreply, state}

  defp schedule(%{poll_ms: poll_ms}) when is_integer(poll_ms),
    do: Process.send_after(self(), :poll, poll_ms)

  defp schedule(_state), do: :ok

  defp poll(%{task: %Task{}} = state), do: state

  defp poll(state) do
    fingerprint = fingerprint(state.dir)

    if fingerprint != state.attempted and fingerprint == state.scanned,
      do: start_load(state, []),
      else: %{state | scanned: fingerprint}
  end

  defp start_load(state, callers) do
    fingerprint = fingerprint(state.dir)
    task = Task.Supervisor.async_nolink(SecantService.TaskSupervisor, Load, :run, [state.dir])
    %{state | task: task, covering: callers, scanned: fingerprint, attempted: fingerprint}
  end

  defp finish(state, result) do
    reply =
      case result do
        {:ok, %{generation: generation}} -> {:ok, generation}
        {:error, diagnostics} -> {:error, diagnostics}
      end

    Enum.each(state.covering, &GenServer.reply(&1, reply))

    last =
      case result do
        {:ok, %{warnings: warnings}} -> %{outcome: :ok, diagnostics: warnings}
        {:error, diagnostics} -> %{outcome: :error, diagnostics: diagnostics}
      end

    state = %{state | task: nil, covering: [], last: Map.put(last, :at, DateTime.utc_now())}

    case state.waiting do
      [] -> state
      waiting -> start_load(%{state | waiting: []}, waiting)
    end
  end

  # each .ex file's relative path, modification time and content hash;
  # :missing for a directory that does not exist. The directory comes from
  # the environment only (see "Trust" below).
  # sobelow_skip ["Traversal.FileModule"]
  defp fingerprint(dir) do
    if File.dir?(dir) do
      dir
      |> Path.join("**/*.ex")
      |> Path.wildcard()
      |> Enum.sort()
      |> Enum.map(fn file ->
        mtime =
          case File.stat(file, time: :posix) do
            {:ok, %{mtime: mtime}} -> mtime
            {:error, _} -> nil
          end

        hash =
          case File.read(file) do
            {:ok, content} -> :crypto.hash(:sha256, content)
            {:error, _} -> nil
          end

        {Path.relative_to(file, dir), mtime, hash}
      end)
    else
      :missing
    end
  end
end
