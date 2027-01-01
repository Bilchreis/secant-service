defmodule SecantService.RowQueue do
  @moduledoc """
  Rows a process has to write, in order, through outages of the database.

  For the processes that record when something was recorded or acquired
  (`SecantService.RecordingTracker` and the acquisition recorders). Every row is
  whole and has an `id`, so a newer version of a row replaces the one that
  waits. One row is written at a time, in a linked task, so a slow database
  never holds up the process. It has to trap exits.

  The queue is part of the state of its process, which decides what follows a
  write:

      queue |> RowQueue.put(row) |> RowQueue.flush(&write/1)

      case RowQueue.result(queue, message) do
        :ignore -> # not about the queue
        {:written, row, queue} -> ...
        {:retry, error, queue} -> # paused: `resume/1` and `flush/2` later
        {:refused, row, error, queue} -> # still there: `drop/2` it, or `pause/1`
      end

  After a failure the row stays where it is. So an old version can never get
  behind or in the place of a newer one.
  """

  alias SecantService.DBErrors

  # the first pause between attempts of a `drain/3`, and the longest
  @retry 100
  @max_retry 1_000

  defstruct waiting: [], writing: nil, paused?: false

  @type row :: %{required(:id) => term(), optional(atom()) => term()}
  @type write :: (row() -> {:ok, term()} | {:error, term()})
  @type t :: %__MODULE__{
          waiting: [row()],
          writing: {Task.t(), row()} | nil,
          paused?: boolean()
        }

  @doc "Adds a row, or replaces the waiting one with its id."
  def put(%__MODULE__{waiting: waiting} = queue, %{id: id} = row) do
    if Enum.any?(waiting, &(&1.id == id)),
      do: update(queue, fn rows -> Enum.map(rows, &if(&1.id == id, do: row, else: &1)) end),
      else: update(queue, &(&1 ++ [row]))
  end

  @doc "Changes the list of waiting rows, the one being written included."
  def update(%__MODULE__{} = queue, fun), do: %{queue | waiting: fun.(queue.waiting)}

  @doc "Removes a row, unless a newer version has replaced it."
  def drop(%__MODULE__{} = queue, row), do: update(queue, &List.delete(&1, row))

  @doc """
  What is not written yet, the row being written included, also if a newer
  version of it waits.
  """
  def rows(%__MODULE__{writing: {_task, row}, waiting: waiting}),
    do: [row | List.delete(waiting, row)]

  def rows(%__MODULE__{waiting: waiting}), do: waiting

  def pause(%__MODULE__{} = queue), do: %{queue | paused?: true}
  def resume(%__MODULE__{} = queue), do: %{queue | paused?: false}

  @doc "Starts to write the first row, unless one is being written or the queue is paused."
  def flush(%__MODULE__{writing: nil, paused?: false, waiting: [row | _]} = queue, write),
    do: %{queue | writing: {start(row, write), row}}

  def flush(%__MODULE__{} = queue, _write), do: queue

  @doc "What a message to the process says about the row being written."
  def result(%__MODULE__{writing: {%Task{ref: ref}, _row}} = queue, {ref, result}) do
    Process.demonitor(ref, [:flush])
    judge(queue, {:ok, result})
  end

  def result(
        %__MODULE__{writing: {%Task{ref: ref}, _row}} = queue,
        {:DOWN, ref, :process, _pid, reason}
      ),
      do: judge(queue, {:exit, reason})

  def result(%__MODULE__{}, _message), do: :ignore

  @doc """
  Writes what is left before the process stops, and tries again what fails for
  now, until `deadline` (monotonic, in ms). Returns what became of the rows, and
  the queue with those that are left: `error` says why, nil if none is.
  """
  @spec drain(t(), write(), integer()) ::
          {%{written: [row()], refused: [{row(), term()}], error: term()}, t()}
  def drain(%__MODULE__{} = queue, write, deadline) do
    {done, queue} =
      drain(resume(queue), write, deadline, @retry, %{written: [], refused: [], error: nil})

    {%{done | written: Enum.reverse(done.written), refused: Enum.reverse(done.refused)}, queue}
  end

  defp drain(%{writing: nil, waiting: []} = queue, _write, _deadline, _delay, done),
    do: {%{done | error: nil}, queue}

  defp drain(%{writing: nil} = queue, write, deadline, delay, done) do
    if remaining(deadline) > 0,
      do: queue |> flush(write) |> drain(write, deadline, delay, done),
      else: {%{done | error: :timeout}, queue}
  end

  defp drain(%{writing: {task, _row}} = queue, write, deadline, delay, done) do
    outcome =
      Task.yield(task, remaining(deadline)) || Task.shutdown(task, :brutal_kill) ||
        {:exit, :timeout}

    case judge(queue, outcome) do
      {:written, row, queue} ->
        drain(queue, write, deadline, @retry, %{done | written: [row | done.written]})

      {:refused, row, error, queue} ->
        done = %{done | refused: [{row, error} | done.refused]}
        queue |> drop(row) |> drain(write, deadline, @retry, done)

      {:retry, error, queue} ->
        if delay < remaining(deadline) do
          Process.sleep(delay)
          queue |> resume() |> drain(write, deadline, min(delay * 2, @max_retry), done)
        else
          {%{done | error: error}, queue}
        end
    end
  end

  # An exception is an answer, e.g. to a row that can't be written. An exit is
  # not: no process of the database is there.
  defp start(row, write) do
    Task.async(fn ->
      try do
        write.(row)
      rescue
        error -> {:error, error}
      end
    end)
  end

  defp judge(%{writing: {_task, row}} = queue, outcome) do
    queue = %{queue | writing: nil}

    case outcome do
      {:ok, {:ok, _}} -> {:written, row, drop(queue, row)}
      {:ok, {:error, error}} -> failed(queue, row, error, DBErrors.transient?(error))
      {:exit, reason} -> failed(queue, row, reason, true)
    end
  end

  defp failed(queue, _row, error, true), do: {:retry, error, pause(queue)}
  defp failed(queue, row, error, false), do: {:refused, row, error, queue}

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)
end
