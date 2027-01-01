defmodule SecantService.AcquisitionRecorder.Keeper do
  @moduledoc """
  Keeps the `SecantService.AcquisitionRecorder` of one node session running,
  apart from the other services of the node.

  Directly under `SecantService.NodeServices`, a recorder that crashes at every
  start would use up the restarts of that supervisor, and with them stop the
  recording of the node's values. Here it only ends its own supervisor, which is
  started again after a pause. The pause doubles, up to a minute, for as long as
  the recorder keeps going down. The next recorder asks the node for an
  acquisition that came and went during the pause.

  While the recorder is down it is not registered as ready or polling, so
  `SecantService.AcquisitionRecorder.Finaliser` leaves the unfinished cycles of
  the session to the next one.
  """
  use GenServer
  require Logger

  alias SecantService.AcquisitionRecorder

  @max_pause :timer.minutes(1)
  # A recorder that ran this long starts over at the short pause
  @stable_after :timer.minutes(1)

  def start_link(node_db), do: GenServer.start_link(__MODULE__, node_db)

  def child_spec(node_db) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [node_db]},
      # the recorder stores what it has before it ends
      shutdown: :infinity
    }
  end

  @doc "The running recorder supervisor, nil while it is down."
  def recorder(keeper), do: GenServer.call(keeper, :recorder)

  @impl true
  def init(node_db) do
    Process.flag(:trap_exit, true)

    state = %{node_db: node_db, recorder: nil, started_at: nil, pause: nil}

    case start_recorder(state, false) do
      # no channels to record
      :ignore -> :ignore
      state -> {:ok, state}
    end
  end

  @impl true
  def handle_call(:recorder, _from, state), do: {:reply, state.recorder, state}

  @impl true
  def handle_info({:EXIT, pid, reason}, %{recorder: pid} = state),
    do: {:noreply, start_later(%{state | recorder: nil}, reason)}

  def handle_info(:start_recorder, state), do: {:noreply, start_recorder(state, true)}
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{recorder: nil}), do: :ok

  def terminate(_reason, %{recorder: recorder}) do
    Supervisor.stop(recorder, :shutdown)
  catch
    # it went down by itself at the same time
    :exit, _reason -> :ok
  end

  defp start_recorder(state, restarted?) do
    state = %{state | started_at: now()}

    case AcquisitionRecorder.start_link(state.node_db, restarted?: restarted?) do
      {:ok, pid} -> %{state | recorder: pid}
      :ignore -> :ignore
      {:error, reason} -> start_later(state, reason)
    end
  end

  defp start_later(state, reason) do
    pause = next_pause(state)

    Logger.error(
      "The acquisition recorder of #{state.node_db.uuid} went down, starting it again in " <>
        "#{pause} ms: #{inspect(reason, limit: 5)}"
    )

    Process.send_after(self(), :start_recorder, pause)
    %{state | pause: pause}
  end

  defp next_pause(%{pause: pause, started_at: started_at}) do
    if pause == nil or now() - started_at >= @stable_after,
      do: Application.get_env(:secant_service, :node_retry_interval, 2_000),
      else: min(pause * 2, @max_pause)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
