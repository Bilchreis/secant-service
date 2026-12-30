defmodule SecantService.RecordingLock do
  # one number for all copies; Postgres keeps the locks of each database apart
  @key 7_239_381_706_110_512
  @interval 2_000
  # for a connection, and for an answer
  @timeout 5_000
  # Postgres ends the connection of a copy that is not heard of any more
  @idle_timeout 15_000
  # another connection has the lock for this long: it is not our own lost one
  @give_up_after 20_000
  # the copy that had the lock has given up by then
  @take_over_after 25_000
  # how long a waiting copy leaves the lock to the copy that recorded, once the
  # database is back
  @settle 10_000

  @moduledoc """
  Decides whether this copy of the service may record: of several that use the
  same database, one does.

  The copy that records holds an advisory lock of Postgres, on a connection of
  its own. Every #{div(@interval, 1000)} s one query takes the lock, or checks
  that it is still held, or takes it back after the connection was lost.
  Postgres releases it when the connection ends, so nothing is left behind after
  a kill, and ends the connection itself once it heard nothing for
  #{div(@idle_timeout, 1000)} s.

  | | The copy records | The copy waits |
  |---|---|---|
  | **It gets the lock** | goes on | starts recording; if it has seen another copy with the lock, after #{div(@take_over_after, 1000)} s |
  | **Another connection has it** | goes on, and stops after #{div(@give_up_after, 1000)} s without a break | waits |
  | **No answer** | goes on | waits |

  The other connection can be this copy's own, lost in a network failure, so a
  copy that is alone never stops because of itself. When a copy takes over, the
  previous one has stopped.

  A copy asks at once on its first connection. If that fails, or once another
  copy had the lock, it asks only after #{div(@settle, 1000)} s on the same
  connection: when the database restarts, the copy that was recording comes
  first.

  The lock is no strict guarantee, as writes do not check it: a copy that is cut
  off from the database while another takes over goes on until it reaches the
  database again.

  `status/0` can be read by everybody without asking this process, which may be
  waiting for the database. It outlives a crash of this process, so recording
  goes on meanwhile. A change is broadcast as `:recording_status` on
  `SecantService.Topics.recording_status/0`.

  With `config :secant_service, recording_lock: false`, as in tests, there is no
  lock, and this copy always may record.
  """
  use GenServer
  require Logger

  alias SecantService.Repo
  alias SecantService.Topics

  @typedoc """
  Why a copy waits: `:other_copy` records, the `:database` can't be reached, or
  recording starts `:soon`.
  """
  @type reason :: :other_copy | :database | :soon
  @type status :: :recording | {:waiting, reason()}

  # `$1` is the connection on which the lock may be taken, nil for any
  @query """
  SELECT pg_backend_pid(),
         CASE WHEN $1::int IS NULL OR $1::int = pg_backend_pid()
              THEN pg_try_advisory_lock($2::bigint) END
  """

  # what the connection has in common with those of the Repo
  @connection ~w(hostname port database username password ssl ssl_opts socket socket_dir
                 socket_options endpoints parameters)a

  @doc """
  Options, for tests: `:name`, `:key`, `:connection` (options for Postgrex) and
  the times `:interval`, `:timeout`, `:idle_timeout`, `:give_up_after`,
  `:take_over_after` and `:settle`.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @spec status(atom()) :: status()
  def status(name \\ __MODULE__) do
    case stored(name) do
      {status, _seen_other?} -> status
      nil -> if enabled?(name), do: {:waiting, :soon}, else: :recording
    end
  end

  @doc "Whether this copy may connect to nodes and record them."
  @spec may_record?(atom()) :: boolean()
  def may_record?(name \\ __MODULE__), do: status(name) == :recording

  # the ones with other names are those of its tests
  defp enabled?(name),
    do: name != __MODULE__ or Application.get_env(:secant_service, :recording_lock, true)

  # With the status is kept whether another copy was seen with the lock. It
  # changes rarely, and is read with every page.
  defp stored(name), do: :persistent_term.get({__MODULE__, name}, nil)

  @doc false
  # public for tests, which have no lock
  def store(name \\ __MODULE__, status, seen_other?) do
    before = status(name)
    :persistent_term.put({__MODULE__, name}, {status, seen_other?})

    # that of a test is nobody else's business
    if status != before and name == __MODULE__,
      do:
        Phoenix.PubSub.broadcast(
          SecantService.PubSub,
          Topics.recording_status(),
          :recording_status
        )

    :ok
  end

  @doc false
  def forget(name \\ __MODULE__), do: :persistent_term.erase({__MODULE__, name})

  @impl true
  def init(opts) do
    name = Keyword.get(opts, :name, __MODULE__)

    if enabled?(name) do
      stored = stored(name)
      {status, seen_other?} = stored || {{:waiting, :soon}, false}

      state = %{
        name: name,
        key: Keyword.get(opts, :key, @key),
        interval: Keyword.get(opts, :interval, @interval),
        timeout: Keyword.get(opts, :timeout, @timeout),
        give_up_after: Keyword.get(opts, :give_up_after, @give_up_after),
        take_over_after: Keyword.get(opts, :take_over_after, @take_over_after),
        settle: Keyword.get(opts, :settle, @settle),
        status: status,
        seen_other?: seen_other?,
        # nothing was asked yet since the service started
        first?: stored == nil,
        # the connection that answered last, and since when it is that one
        backend: nil,
        # since when, without a break: another connection has the lock while we
        # record, and we have it while we wait
        refused_since: nil,
        granted_since: nil
      }

      # linked: without the connection the lock is lost, and the other way round
      {:ok, connection} = Postgrex.start_link(connection_options(opts, state))
      {:ok, Map.put(state, :connection, connection), {:continue, :ask}}
    else
      :ignore
    end
  end

  defp connection_options(opts, state) do
    parameters = [
      application_name: "secant_recording_lock",
      idle_session_timeout: to_string(Keyword.get(opts, :idle_timeout, @idle_timeout))
    ]

    Repo.config()
    |> Keyword.take(@connection)
    |> Keyword.merge(Keyword.get(opts, :connection, []))
    |> Keyword.update(:parameters, parameters, &Keyword.merge(&1, parameters))
    |> Keyword.merge(
      pool_size: 1,
      timeout: state.timeout,
      backoff_min: min(500, state.interval),
      backoff_max: state.interval,
      # how long a query waits for the connection
      queue_target: div(state.timeout, 3),
      queue_interval: div(state.timeout, 3)
    )
  end

  @impl true
  def handle_continue(:ask, state), do: {:noreply, ask(state)}

  @impl true
  def handle_info(:ask, state), do: {:noreply, ask(state)}
  def handle_info(_message, state), do: {:noreply, state}

  defp ask(state) do
    answer = query(state, ask_on(state, now()))
    Process.send_after(self(), :ask, state.interval)
    state |> judge(answer, now()) |> announce(state)
  end

  # `:any`: ask on whatever connection there is. `:none`: only find out which
  # one that is
  defp ask_on(%{status: :recording}, _now), do: :any
  defp ask_on(%{first?: true}, _now), do: :any

  defp ask_on(%{backend: {pid, since}, settle: settle}, now) when now - since >= settle,
    do: pid

  defp ask_on(_state, _now), do: :none

  defp query(state, ask_on) do
    # no connection has the number 0
    only = %{any: nil, none: 0}
    params = [Map.get(only, ask_on, ask_on), state.key]

    case Postgrex.query(state.connection, @query, params, timeout: state.timeout) do
      {:ok, %{rows: [[backend, got?]]}} -> {backend, got?}
      {:error, _reason} -> :no_answer
    end
  end

  # What an answer means: `{connection, got it?}`, with nil if the lock was not
  # asked for, or `:no_answer`. See the table above.
  defp judge(%{status: :recording} = state, answer, now) do
    case answer do
      {_backend, false} ->
        since = state.refused_since || now

        if now - since >= state.give_up_after,
          do: wait(%{state | refused_since: nil}, :other_copy),
          else: %{state | refused_since: since}

      _got_it_or_no_answer ->
        %{state | refused_since: nil}
    end
  end

  defp judge(state, :no_answer, _now),
    do: %{state | first?: false, backend: nil} |> wait(:database)

  defp judge(state, {pid, got?}, now) do
    state = %{state | first?: false, backend: backend(state.backend, pid, now)}

    case got? do
      true -> take(state, now)
      false -> wait(state, :other_copy)
      nil -> wait(state, if(state.seen_other?, do: :other_copy, else: :soon))
    end
  end

  defp backend({pid, since}, pid, _now), do: {pid, since}
  defp backend(_previous, pid, now), do: {pid, now}

  defp take(state, now) do
    since = state.granted_since || now

    if not state.seen_other? or now - since >= state.take_over_after,
      do: %{state | status: :recording, seen_other?: false, granted_since: nil},
      else: %{state | status: {:waiting, :soon}, granted_since: since}
  end

  defp wait(state, reason) do
    %{
      state
      | status: {:waiting, reason},
        granted_since: nil,
        seen_other?: state.seen_other? or reason == :other_copy
    }
  end

  defp announce(state, before) do
    if {state.status, state.seen_other?} != {before.status, before.seen_other?},
      do: store(state.name, state.status, state.seen_other?)

    if state.status != before.status, do: log(state.status)
    state
  end

  defp log(:recording), do: Logger.info("This copy of the service may record")

  defp log({:waiting, :other_copy}),
    do: Logger.warning("Another copy of the service records into this database, waiting")

  defp log({:waiting, :database}),
    do: Logger.warning("Not recording yet: the database can't be reached")

  defp log({:waiting, :soon}), do: Logger.info("Recording starts soon")

  defp now, do: System.monotonic_time(:millisecond)
end
