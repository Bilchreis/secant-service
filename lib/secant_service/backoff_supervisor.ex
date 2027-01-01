defmodule SecantService.BackoffSupervisor do
  @moduledoc """
  Keeps one child process running, however often it crashes, and never passes a
  crash on.

  Under a `Supervisor`, a child that crashes at every start uses up the restarts
  of that supervisor and takes its siblings down with it. With this process in
  between, the supervisor does not notice: the child is started again at once
  the first time, and then after pauses that double. A child that ran for
  `:stable_after` starts over.

      children = [
        {SecantService.BackoffSupervisor, child: {MyWorker, arg}}
      ]

  Only for a child whose siblings can do without it: they are not told that it
  is down. What a worker can expect to fail, like a connection, it should retry
  itself.

  ## Options

    * `:child` - the child, as in `Supervisor.start_link/2`. Its `:restart` is
      ignored: it is always started again. Required
    * `:restart_as` - what to start instead when it is started again, by default
      the same
    * `:label` - what the log calls the child, by default its id
    * `:min_pause` - the first pause, in ms. Default 2 s
    * `:max_pause` - the longest pause. Default 1 min
    * `:stable_after` - default 1 min
  """
  use GenServer
  require Logger

  @default_shutdown 5_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "The id is that of the child, so one supervisor can hold several."
  def child_spec(opts) do
    %{
      id: spec(opts[:child]).id,
      start: {__MODULE__, :start_link, [opts]},
      # the child's own limit applies, see terminate/2
      shutdown: :infinity
    }
  end

  @doc "The running child, nil during a pause."
  def child(supervisor), do: GenServer.call(supervisor, :child)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    child = spec(Keyword.fetch!(opts, :child))

    state = %{
      child: child,
      restart_as: spec(opts[:restart_as] || child),
      label: opts[:label] || inspect(child.id),
      min_pause: Keyword.get(opts, :min_pause, 2_000),
      max_pause: Keyword.get(opts, :max_pause, :timer.minutes(1)),
      stable_after: Keyword.get(opts, :stable_after, :timer.minutes(1)),
      pid: nil,
      started_at: nil,
      # before the last start, nil if there was no restart yet
      pause: nil
    }

    case start(state) do
      {:ok, state} -> {:ok, state}
      :ignore -> :ignore
    end
  end

  @impl true
  def handle_call(:child, _from, state), do: {:reply, state.pid, state}

  @impl true
  def handle_info({:EXIT, pid, reason}, %{pid: pid} = state),
    do: {:noreply, start_later(%{state | pid: nil}, reason)}

  def handle_info(:start, state) do
    case start(%{state | child: state.restart_as}) do
      {:ok, state} -> {:noreply, state}
      # it has nothing to do any more
      :ignore -> {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # As a supervisor ends its children
  @impl true
  def terminate(_reason, %{pid: nil}), do: :ok

  def terminate(_reason, %{pid: pid, child: child}) do
    ref = Process.monitor(pid)

    case Map.get(child, :shutdown, @default_shutdown) do
      :brutal_kill ->
        kill(pid, ref)

      timeout ->
        Process.exit(pid, :shutdown)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        after
          timeout -> kill(pid, ref)
        end
    end
  end

  defp kill(pid, ref) do
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    end
  end

  defp spec(child), do: Supervisor.child_spec(child, [])

  defp start(%{child: %{start: {module, function, args}}} = state) do
    state = %{state | started_at: now()}

    case apply(module, function, args) do
      {:ok, pid} -> {:ok, %{state | pid: pid}}
      :ignore -> :ignore
      {:error, reason} -> {:ok, start_later(state, reason)}
    end
  end

  defp start_later(state, reason) do
    pause = next_pause(state)

    Logger.error(
      "#{state.label} went down, starting it again in #{pause} ms: " <>
        inspect(reason, limit: 5)
    )

    Process.send_after(self(), :start, pause)
    %{state | pause: pause}
  end

  defp next_pause(%{pause: pause} = state) do
    cond do
      pause == nil or now() - state.started_at >= state.stable_after -> 0
      pause == 0 -> state.min_pause
      true -> min(pause * 2, state.max_pause)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
