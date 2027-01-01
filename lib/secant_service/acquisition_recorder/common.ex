defmodule SecantService.AcquisitionRecorder.Common do
  @moduledoc false

  import SecantService.Util, only: [is_node_time: 1]

  require Logger

  alias SecantService.AcquisitionData.Decode
  alias SecantService.ClientNode
  alias SecantService.DBErrors
  alias SecantService.NodeValues
  alias SecantService.RowQueue
  alias SecantService.SecNodes
  alias SecantService.Topics

  @write_retry 5_000
  @settle_retry 1_000
  @settle_retry_max 30_000

  # -- status codes --------------------------------------------------------------

  def busy?(code), do: is_integer(code) and code >= 300 and code < 400
  def preparing?(code), do: is_integer(code) and code >= 340 and code < 350

  def prepared?(code) do
    is_integer(code) and rem(code, 100) >= 50 and rem(code, 100) < 60 and
      div(code, 100) in [1, 2, 4]
  end

  # -- time helpers --------------------------------------------------------------

  # the `t` qualifier (unix seconds), or now
  def at(%{t: t}) when is_number(t), do: from_seconds(t)
  def at(%{"t" => t}) when is_number(t), do: from_seconds(t)
  def at(_qualifiers), do: DateTime.utc_now()

  def from_seconds(t) when is_node_time(t),
    do: DateTime.from_unix!(round(t * 1_000_000), :microsecond)

  # a node's clock or unit gone wrong is now
  def from_seconds(_t), do: DateTime.utc_now()

  def not_before(at, nil), do: at
  def not_before(at, start), do: Enum.max([at, start], DateTime)

  def remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  # -- node connection state -----------------------------------------------------

  def snapshot(%{node: nil} = state, put_node_fun) do
    case ClientNode.snapshot(state.node_id) do
      {:ok, pid, node} -> put_node_fun.(%{state | monitor: Process.monitor(pid)}, node)
      :error -> state
    end
  end

  def snapshot(state, _put_node_fun), do: state

  def monitor(%{monitor: nil} = state) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, state.node_id) do
      [{pid, _}] -> %{state | monitor: Process.monitor(pid)}
      [] -> state
    end
  end

  def monitor(state), do: state

  def possible?(%{node: %{state: :initialized, active: true, uuid: uuid}, uuid: uuid}), do: true
  def possible?(_state), do: false

  def other_session?(%{node: node, uuid: uuid}), do: ClientNode.other_session?(node, uuid)

  # Whether the statuses known in `was` say nothing about the node as of `now`.
  # They count from when the connection was initialised: activating a node
  # sends all its values before it is reported active. Those from before a
  # disconnect, or from before it was deactivated, are forgotten.
  def forget_statuses?(was, now) do
    not initialised?(was) or not initialised?(now) or (possible?(was) and not possible?(now))
  end

  # At start on a node that is being activated, its statuses may have come
  # already: they are read from its values once it is active.
  def statuses_missed?(state), do: initialised?(state) and not possible?(state)

  defp initialised?(%{node: %{state: :initialized}}), do: true
  defp initialised?(_state), do: false

  # The current status of each controller, while the node is recorded
  def known_statuses(state, controller_names) do
    if possible?(state), do: current_statuses(state, controller_names), else: %{}
  end

  # The client is asked after they were read: they can be of the session that
  # follows this one. Without an answer the node is in a handshake or gone, and
  # sends them again after it.
  def current_statuses(%{node_id: node_id, uuid: uuid}, controller_names) do
    statuses = read_statuses(node_id, controller_names)

    if statuses != %{} and not match?({:ok, _pid, %{uuid: ^uuid}}, ClientNode.snapshot(node_id)),
      do: %{},
      else: statuses
  end

  defp read_statuses(node_id, controller_names) do
    case NodeValues.get_values(node_id) do
      {:ok, values} when is_map(values) ->
        for module <- controller_names,
            %{data_report: [[code, text | _] | rest]} <- [get_in(values, [module, "status"])],
            is_integer(code),
            into: %{},
            do: {module, {code, text, at(List.first(rest) || %{})}}

      _ ->
        %{}
    end
  end

  # -- settling helpers ----------------------------------------------------------

  # The recorder of these controllers has read their unfinished cycles, and
  # registered those it polls: see `Finaliser.recorder_ready?/2`
  def register_ready(uuid, controller_names) do
    if Process.whereis(Registry.AcquisitionPolling) do
      for name <- controller_names,
          do: Registry.register(Registry.AcquisitionPolling, {:ready, uuid, name}, nil)
    end

    :ok
  end

  def latest_record(records) do
    Enum.find(records, &(&1.state == :open)) ||
      Enum.max_by(records, & &1.inserted_at, DateTime)
  end

  # the node's id of the acquisition that `chunks` belong to
  def first_acquisition(chunks),
    do: chunks |> Enum.map(& &1.acquisition) |> Enum.min(fn -> nil end)

  # an exit means a database process isn't there (yet)
  def retry_read?({:exit, _reason}), do: true
  def retry_read?(error), do: DBErrors.transient?(error)

  def next_settle_retry(nil),
    do: Application.get_env(:secant_service, :acquisition_settle_retry, @settle_retry)

  def next_settle_retry(last), do: min(last * 2, @settle_retry_max)

  def read_unfinished(uuid) do
    Application.get_env(
      :secant_service,
      :acquisition_read_unfinished,
      &SecNodes.unfinished_acquisition_cycles/1
    ).(uuid)
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  # -- telemetry & logging -------------------------------------------------------

  # runs a request, emitting the fetch telemetry; `fun` returns {result, bytes, outcome}
  def measure(equipment_id, channel, fun) do
    started = System.monotonic_time()
    {result, bytes, outcome} = fun.()

    :telemetry.execute(
      [:secant_service, :acquisition_recorder, :fetch],
      %{duration: System.monotonic_time() - started, bytes: bytes},
      %{equipment_id: equipment_id, channel: channel.channel, result: outcome}
    )

    {result, bytes}
  end

  def describe(:timeout), do: "no reply within the command timeout"
  def describe({:unusable, reason}), do: "unusable result: #{reason}"
  def describe(other), do: inspect(other, limit: 5)

  # -- channel storage, thinning & summaries -------------------------------------

  # `whole?`: every stored channel holds all of its samples. Channels need not
  # have the same number of samples: `sample_count` is the most any has.
  def summary(channels, stored, whole?) do
    sample_count =
      stored |> Enum.map(fn {_channel, row} -> List.last(row.len) end) |> Enum.max(fn -> nil end)

    %{
      complete: whole? and length(stored) == length(channels) and channels != [],
      truncated: Enum.any?(stored, fn {ch, row} -> Decode.truncated?(row.len, ch.result) end),
      sample_count: sample_count,
      data_bytes: stored |> Enum.map(fn {_, row} -> row.byte_size end) |> Enum.sum()
    }
  end

  # one stride for every one-dimensional channel of a cycle, so the thinned
  # copies keep the same indices even when the lengths differ
  def common_stride(lens) do
    case for [n] <- lens, do: n do
      [] -> nil
      ns -> Decode.thin_stride(Enum.max(ns))
    end
  end

  def channel_row(cycle_id, channel, data, stride) do
    {encoding, encoded} = Decode.encode(data)
    {stride, thin} = thinned(data, stride)

    %{
      cycle_id: cycle_id,
      role: channel.role,
      channel: channel.channel,
      datainfo: channel.result,
      elementtype: data.elementtype,
      len: data.len,
      unit: channel.unit,
      encoding: encoding,
      data: encoded,
      thin: thin,
      thin_stride: stride,
      byte_size: byte_size(encoded) + byte_size(thin || <<>>)
    }
  end

  # at stride 1 the copy would hold every sample: plots read `data` instead
  defp thinned(%{len: [_]}, 1), do: {1, nil}
  defp thinned(data, stride), do: Decode.thin(data, stride) || {nil, nil}

  def store_row(row, deadline) do
    what = "store #{row.role} of acquisition cycle #{row.cycle_id}"

    case retrying(fn -> store_channel().(row) end, deadline, what) do
      {:ok, _} -> :ok
      :error -> :error
    end
  end

  def store_channel do
    Application.get_env(
      :secant_service,
      :acquisition_store_channel,
      &SecNodes.store_acquisition_channel_data/1
    )
  end

  # runs `fun` (returning {:ok, _} or {:error, _}) again while the database
  # can't be reached, until `deadline`
  def retrying(fun, deadline, what, backoff \\ 1_000) do
    case safely(fun) do
      {:ok, _} = ok ->
        ok

      {:error, error} ->
        if DBErrors.transient?(error) and System.monotonic_time(:millisecond) + backoff < deadline do
          Process.sleep(backoff)
          retrying(fun, deadline, what, min(backoff * 2, 30_000))
        else
          Logger.error("Could not #{what}: " <> inspect(error, limit: 5))
          :error
        end
    end
  end

  # -- writing cycle rows --------------------------------------------------------

  # The rows wait in `state.writes`, a RowQueue. `handoff` in a row is a mark of
  # the Incremental recorder, see there.
  def write_cycle(row), do: row |> Map.delete(:handoff) |> SecNodes.record_acquisition_cycle()

  # What a message says about the row being written. Once it is written or
  # refused, `left` is called with the row and which of the two it was.
  def written(state, message, left \\ fn _row, _outcome -> :ok end) do
    case RowQueue.result(state.writes, message) do
      :ignore ->
        state

      {:written, row, queue} ->
        broadcast(state.uuid, row.id)
        left.(row, :written)
        %{state | writes: queue}

      {:retry, _error, queue} ->
        Process.send_after(self(), :retry_write, @write_retry)
        %{state | writes: queue}

      {:refused, row, error, queue} ->
        log_refused(row, error)
        left.(row, :refused)
        %{state | writes: RowQueue.drop(queue, row)}
    end
  end

  # before a stop: the rows that were written by then, the others stay
  def drain(state, deadline) do
    {done, queue} = RowQueue.drain(state.writes, &write_cycle/1, deadline)
    for {row, error} <- done.refused, do: log_refused(row, error)
    {done.written, %{state | writes: queue}}
  end

  def log_lost(state) do
    with [_ | _] = rows <- RowQueue.rows(state.writes) do
      Logger.warning(
        "Could not write #{length(rows)} acquisition cycle changes of #{state.uuid} on stop"
      )
    end

    :ok
  end

  defp log_refused(row, error) do
    Logger.error("Dropped a change of acquisition cycle #{row.id}: #{inspect(error, limit: 5)}")
  end

  def safely(fun) do
    fun.()
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  def broadcast(uuid, cycle_id) do
    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      Topics.acquisition_cycles(uuid),
      {:acquisition_cycle, uuid, cycle_id}
    )
  end
end
