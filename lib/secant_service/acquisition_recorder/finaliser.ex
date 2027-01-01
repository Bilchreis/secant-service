defmodule SecantService.AcquisitionRecorder.Finaliser do
  @moduledoc """
  Joins the stored `AcquisitionChannelChunk` rows of a cycle that has ended
  into `AcquisitionChannelData`, marks the `AcquisitionCycle` `:done`, and
  deletes the chunks.

  An Oban worker, so slow joins of large acquisitions never block a recorder,
  and what waits is in the database and outlasts a restart. A job with a
  `cycle_id` finalises that cycle. One without arguments (the sweep, every five
  minutes, and when a session is archived) creates a job for each cycle that
  waits for one. So the sweep is also what tries again: a job has one attempt.

  ## Whose turn it is

  A cycle that its recorder works on, or may still take up, is not touched
  (`turn?/2`). A job can be older than the recorder, so it checks this itself.
  It is a cycle's turn, unless a recorder polls it (registered in
  `Registry.AcquisitionPolling`), when

    * it is done and has chunks left;
    * its session is over and has no running services. One that is `:active`
      without services is about to be recorded, or archived;
    * it is `:pending`, and the controller's recorder has read its unfinished
      cycles (`recorder_ready?/2`) without taking this one up.

  It is nobody's turn before the web server runs: a service that is started a
  second time on the same port must end without changing anything.

  ## No sample is lost

  A cycle is done only once every channel is stored. Only chunks whose samples
  are in the channel data are deleted. Chunks that turn up after that, from a
  recorder that was started again meanwhile, are found by the next sweep and
  added to the channel data.
  """
  use Oban.Worker, queue: :acquisition_finaliser, max_attempts: 1

  import Ash.Expr, only: [expr: 1]
  require Logger

  alias SecantService.Acquisition
  alias SecantService.AcquisitionData.Decode
  alias SecantService.AcquisitionRecorder.Common
  alias SecantService.NodeSupervisor
  alias SecantService.RecordingControl
  alias SecantService.SecNodes

  # -- handing over --------------------------------------------------------------

  @doc """
  Has `cycle_id` finalised in the background. Returns at once: a busy database
  must not hold up the caller. If the job can't be stored, the next sweep finds
  the cycle.
  """
  def enqueue(cycle_id) when is_binary(cycle_id),
    do: insert_later(cycle_job(cycle_id), "cycle #{cycle_id}")

  @doc "Has the cycles of sessions that have ended looked for now. Returns at once."
  def sweep_soon, do: insert_later(new(%{}), "the cycles of ended sessions")

  # one job at a time for each cycle
  defp cycle_job(cycle_id),
    do: new(%{"cycle_id" => cycle_id}, unique: [period: :infinity, states: :incomplete])

  defp insert_later(job, what) do
    Task.Supervisor.start_child(SecantService.TaskSupervisor, fn -> insert(job, what) end)
    :ok
  end

  defp insert(job, what) do
    with {:error, error} <- Common.safely(fn -> Oban.insert(job) end) do
      Logger.warning(
        "Could not have #{what} finalised now, the next sweep does it: " <> short(error)
      )
    end
  end

  # -- whose turn it is ----------------------------------------------------------

  @doc "Whether a live incremental recorder is currently polling `cycle_id`."
  def polled?(cycle_id), do: registered?(cycle_id)

  @doc """
  Whether the recorder of a controller runs and has read the unfinished cycles
  of the session. Until then it may still take any of them up.
  """
  def recorder_ready?(uuid, controller), do: registered?({:ready, uuid, controller})

  defp registered?(key) do
    case Process.whereis(Registry.AcquisitionPolling) do
      nil -> false
      _pid -> Registry.lookup(Registry.AcquisitionPolling, key) != []
    end
  end

  @doc "Whether `cycle`, of a session in `session_state`, may be finalised now."
  def turn?(cycle, session_state) do
    # `polled?` last: a recorder registers the cycles it takes up before it
    # says that it has read them all
    up?() and given_up?(cycle, session_state) and not polled?(cycle.id)
  end

  # the application starts RecordingControl last, after the web server
  defp up?, do: Process.whereis(RecordingControl) != nil

  defp given_up?(%{state: :done}, _session_state), do: true

  defp given_up?(cycle, session_state) do
    if MapSet.member?(NodeSupervisor.running_uuids(), cycle.sec_node_id),
      do: cycle.state == :pending and recorder_ready?(cycle.sec_node_id, cycle.controller),
      else: session_state != :active
  end

  # -- the jobs ------------------------------------------------------------------

  # before the lifeline (30 min) takes the job for lost
  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(20)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"cycle_id" => cycle_id}}) do
    with {:error, error} <- Common.safely(fn -> finalise(cycle_id) end),
         do: failed("finalise acquisition cycle #{cycle_id}", error)
  end

  def perform(%Oban.Job{}) do
    with {:error, error} <- Common.safely(&sweep/0),
         do: failed("look for acquisition cycles to finalise", error)
  end

  defp failed(what, error) do
    reason = short(error)
    Logger.error("Could not #{what}, the next sweep tries again: #{reason}")
    {:error, reason}
  end

  # an Ash error can hold the samples that were refused
  defp short(error) when is_exception(error),
    do: error |> Exception.message() |> String.slice(0, 500)

  defp short(error) when is_binary(error), do: error
  defp short(error), do: error |> inspect(limit: 5, printable_limit: 200) |> String.slice(0, 500)

  defp sweep do
    with {:ok, cycles} <- SecNodes.cycles_needing_finalisation() do
      for cycle <- cycles,
          turn?(cycle, cycle.session_state),
          do: Oban.insert!(cycle_job(cycle.id))

      :ok
    end
  end

  defp finalise(cycle_id) do
    with {:ok, %{} = cycle} <- read_cycle(cycle_id),
         true <- turn_now?(cycle),
         :ok <- store_channels(cycle) do
      SecNodes.delete_stored_acquisition_chunks(cycle_id)
    else
      # deleted with its session
      {:ok, nil} -> :ok
      false -> :ok
      {:error, _} = error -> error
    end
  end

  defp read_cycle(cycle_id),
    do: SecNodes.get_acquisition_cycle(cycle_id, not_found_error?: false)

  defp turn_now?(cycle) do
    case SecNodes.get_sec_node_state(cycle.sec_node_id, not_found_error?: false) do
      {:ok, %{state: session_state}} -> turn?(cycle, session_state)
      {:ok, nil} -> false
      {:error, _} = error -> error
    end
  end

  # -- joining -------------------------------------------------------------------

  # Stores what the channel data lacks. `false` if the recorder has worked on
  # the cycle meanwhile.
  defp store_channels(cycle) do
    with {:ok, chunks} <- SecNodes.acquisition_chunks(cycle.id),
         {:ok, stored} <- SecNodes.stored_acquisition_channels(cycle.id),
         cycle = %{cycle | acquisition: cycle.acquisition || Common.first_acquisition(chunks)},
         stored = Map.new(stored, &{&1.role, &1}),
         ends = Enum.reduce(chunks, lengths(stored), &later_end/2),
         {:ok, channels} <- channels(cycle),
         :ok <- described(Map.keys(ends), channels),
         stride = stride(chunks ++ Map.values(stored), ends),
         {:ok, rows} <- store_channels(cycle, channels, stored, ends, stride),
         :ok <- finish(cycle, Common.summary(channels, rows, cycle.complete)) do
      Common.broadcast(cycle.sec_node_id, cycle.id)
    end
  end

  # how many samples each channel has
  defp lengths(stored), do: Map.new(stored, fn {role, row} -> {role, List.last(row.len)} end)

  defp later_end(%{role: role, start: start, count: count}, ends),
    do: Map.update(ends, role, start + count, &max(&1, start + count))

  defp channels(cycle) do
    with {:ok, node} <- SecNodes.get_sec_node(cycle.sec_node_id) do
      controllers = Acquisition.recordable_controllers(node.modules)
      name = cycle.controller
      {:ok, Enum.find_value(controllers, [], fn {c, channels} -> c.name == name && channels end)}
    end
  end

  defp described(roles, channels) do
    case roles -- Enum.map(channels, & &1.role) do
      [] -> :ok
      unknown -> {:error, "samples of #{Enum.join(unknown, ", ")}, which is not described"}
    end
  end

  # One for all one-dimensional channels, so their thinned copies line up.
  # Channels need not have the same number of samples: some get one only for
  # some records.
  defp stride(parts, ends) do
    for(%{role: role, len: [_]} <- parts, uniq: true, do: role)
    |> Enum.map(&[ends[&1]])
    |> Common.common_stride()
  end

  # one channel after the other: each can be large
  defp store_channels(cycle, channels, stored, ends, stride) do
    channels
    |> Enum.filter(&Map.has_key?(ends, &1.role))
    |> Enum.reduce_while({:ok, []}, fn channel, {:ok, rows} ->
      case store_channel(cycle, channel, stored[channel.role], ends[channel.role], stride) do
        {:ok, row} -> {:cont, {:ok, [{channel, row} | rows]}}
        {:error, error} -> {:halt, {:error, "channel #{channel.role}: " <> short(error)}}
      end
    end)
  end

  defp store_channel(cycle, channel, stored, count, stride) do
    if stored && List.last(stored.len) == count && stored.thin_stride in [nil, stride] do
      {:ok, stored}
    else
      with {:ok, data} <- joined(cycle, channel.role, stored, count),
           row = Common.channel_row(cycle.id, channel, data, stride),
           {:ok, _} <- Common.store_channel().(row),
           do: {:ok, row}
    end
  end

  defp joined(cycle, role, stored, count) do
    query = [filter: [role: role, acquisition: cycle.acquisition]]

    with {:ok, chunks} <- SecNodes.acquisition_chunks(cycle.id, query: query, load: [:data]),
         {:ok, first} <- samples(stored),
         do: chunks |> Decode.join(first) |> whole(count)
  end

  defp whole(nil, _count), do: {:error, "the first samples are missing"}

  defp whole(%{len: len} = data, count) do
    case List.last(len) do
      n when n >= count -> {:ok, data}
      n -> {:error, "only #{n} of #{count} samples can be joined"}
    end
  end

  defp samples(nil), do: {:ok, nil}

  defp samples(stored) do
    with {:ok, %{elementtype: type} = row} <- Ash.load(stored, [:data]),
         do:
           {:ok,
            %{elementtype: type, len: row.len, data: Decode.decode(row.encoding, type, row.data)}}
  end

  # the row of a done cycle never changes
  defp finish(%{state: :done}, _summary), do: :ok

  # Its recorder may have been started again during a long join. If it works on
  # the cycle, or has written its row since, what was joined is not the last
  # word: the row stays as it is, and a later sweep starts over.
  defp finish(cycle, summary) do
    unchanged = expr(state != :done and updated_at == ^cycle.updated_at)

    with true <- turn_now?(cycle),
         {:ok, %{state: :done}} <-
           SecNodes.record_acquisition_cycle(done_row(cycle, summary),
             upsert_condition: unchanged
           ) do
      :ok
    else
      {:error, _} = error -> error
      _taken_up -> false
    end
  end

  defp done_row(cycle, summary) do
    cycle
    |> Map.take([
      :id,
      :sec_node_id,
      :controller,
      :started_at,
      :ended_at,
      :end_status_code,
      :end_status_text,
      :acquisition
    ])
    |> Map.merge(%{state: :done, catch_up: false})
    |> Map.merge(summary)
  end
end
