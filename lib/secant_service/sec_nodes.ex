defmodule SecantService.SecNodes do
  @moduledoc """
  Domain for managing SECoP nodes and their metadata.

  This module is the interface to the data: the web layer and the node
  processes call these functions rather than `Ash.*` directly.
  """

  use Ash.Domain,
    otp_app: :secant_service

  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias SecantService.SecNodes.{Reading, SecNode}

  resources do
    resource SecantService.SecNodes.Command

    resource SecantService.SecNodes.Module do
      define :get_module,
        action: :read,
        get_by: [:id],
        default_options: [load: [sec_node: [:node_id]]]
    end

    resource SecantService.SecNodes.Reading do
      # A parameter's readings, oldest first unless `order: :desc`. Readings
      # are many and can be large arrays: select the columns you need
      # (`query: [select: ...]`), and don't load relationships on them.
      define :readings, action: :for_parameter, args: [:parameter_id]

      # The newest reading (at or before `end_timestamp`), or nil
      define :latest_reading,
        action: :latest_for_parameter,
        args: [:parameter_id],
        get?: true,
        not_found_error?: false
    end

    resource SecantService.SecNodes.RecordingSpan do
      # writes a span whole, by id; see SecantService.RecordingTracker
      define :record_span, action: :record
      define :open_span, action: :open_for_session, args: [:sec_node_id], not_found_error?: false
      # every span of a session, oldest first (the system views' timeline)
      define :spans_of_session, action: :for_session, args: [:sec_node_id]
    end

    resource SecantService.SecNodes.AcquisitionCycle do
      # writes a cycle whole, by id; see SecantService.AcquisitionRecorder
      define :record_acquisition_cycle, action: :record
      define :get_acquisition_cycle, action: :read, get_by: [:id]
      define :recount_acquisition_cycle, action: :recount
      # the session page: newest first, paginated
      define :acquisition_cycles_of_session, action: :for_session, args: [:sec_node_id]
      define :unfinished_acquisition_cycles, action: :unfinished_for_session, args: [:sec_node_id]

      define :unfinished_controller_cycles,
        action: :unfinished_for_controller,
        args: [:sec_node_id, :controller]

      define :acquisition_cycles_by_acquisition,
        action: :by_acquisition,
        args: [:sec_node_id, :controller, :acquisition]

      define :controller_cycles_in_window,
        action: :in_window_for_controller,
        args: [:sec_node_id, :controller, {:optional, :from}, {:optional, :to}]
    end

    resource SecantService.SecNodes.AcquisitionChannelData do
      define :store_acquisition_channel_data, action: :store
    end

    resource SecantService.SecNodes.AcquisitionChannelChunk do
      # the parts of a running cycle's data; see SecantService.AcquisitionRecorder
      define :store_acquisition_chunk, action: :store
      define :acquisition_chunks, action: :for_cycle, args: [:cycle_id]
    end

    resource SecantService.SecNodes.Parameter do
      define :get_parameter,
        action: :read,
        get_by: [:id],
        default_options: [load: [module: [sec_node: [:node_id]]]]

      define :parameters_of_node, action: :by_node_uuid, args: [:node_uuid]
      define :history_window, args: [:parameter_id, :from_ms, :to_ms]
      define :history_resolution, args: [:parameter_id, :from_ms, :to_ms]
    end

    resource SecantService.SecNodes.SecNode do
      # a session with everything it described, as the node services and
      # the node pages use it
      define :get_sec_node,
        action: :read,
        get_by: [:uuid],
        default_options: [load: [:node_id, modules: [:parameters, :commands]]]

      # only what the background jobs fill in (the SECoP check, where the
      # systems are defined), for a process that already holds the node
      define :get_sec_node_background_results,
        action: :read,
        get_by: [:uuid],
        default_options: [query: [select: [:uuid, :check_result, :schemata]]]

      # the sessions among `uuids`, as `get_sec_node` gives one
      define :get_sec_nodes,
        action: :among,
        args: [:uuids],
        default_options: [load: [:node_id, modules: [:parameters, :commands]]]

      # the node's describe message, for a listed session
      define :get_sec_node_description,
        action: :read,
        get_by: [:uuid],
        default_options: [query: [select: [:uuid, :describe_message]]]

      define :get_sec_node_state,
        action: :read,
        get_by: [:uuid],
        default_options: [query: [select: [:uuid, :state]]]

      define :upsert_sec_node, action: :upsert
      define :active_sec_nodes, action: :active
      define :ended_sec_nodes_among, action: :ended_among, args: [:uuids]
      define :archive_sec_node, action: :archive
      define :reactivate_sec_node, action: :reactivate
      define :trash_sec_node, action: :trash
      define :restore_sec_node, action: :restore
      define :toggle_sec_node_favourite, action: :toggle_favourite
      define :purge_trashed_sec_nodes, action: :purge_all_trashed
    end
  end

  @doc """
  One page of the data browser: nodes of a tab (`:all`, `:active`,
  `:archived`, `:trashed`, `:favourite`), sorted, filtered and paginated by
  the AshPagify `params`.
  """
  def browse_sec_nodes(state_filter, params, opts \\ []) do
    AshPagify.validate_and_run(SecNode, params, [action: :node_only] ++ opts, state_filter)
  end

  @doc """
  One page of a parameter's stored readings for the history table, sorted
  and paginated by the AshPagify `params`.
  """
  def browse_readings(parameter, params, opts \\ []) do
    select = Enum.uniq([:id, :timestamp, Reading.Storage.column(parameter), :value_json])
    opts = Keyword.put_new(opts, :query, select: select)

    AshPagify.validate_and_run(Reading, params, [action: :for_parameter] ++ opts, %{
      parameter_id: parameter.id
    })
  end

  @doc """
  What this server holds, for the landing page: sessions recording now, the
  modules of those sessions, and all sessions not in the trash.
  """
  def overview_counts do
    %{
      recording: SecNode |> Ash.Query.for_read(:active) |> Ash.count!(),
      modules:
        SecantService.SecNodes.Module
        |> Ash.Query.filter(sec_node.state == :active)
        |> Ash.count!(),
      sessions: SecNode |> Ash.Query.filter(state != :trashed) |> Ash.count!()
    }
  end

  @doc "Schedule the cleanup trigger now (old sessions move to the trash in the background)."
  def schedule_cleanup, do: AshOban.schedule(SecNode, :cleanup_old_nodes)

  @doc """
  Deletes the chunks of one channel of an acquisition cycle that hold nothing
  beyond its first `count` samples (once those are in its channel data).
  """
  def delete_acquisition_chunks(cycle_id, role, acquisition, count) do
    SecantService.SecNodes.AcquisitionChannelChunk
    |> Ash.Query.filter(
      cycle_id == ^cycle_id and role == ^role and acquisition == ^acquisition and
        start + count <= ^count
    )
    |> Ash.bulk_destroy(:destroy, %{}, strategy: [:atomic, :stream], return_errors?: true)
    |> case do
      %Ash.BulkResult{status: :success} -> :ok
      %Ash.BulkResult{errors: errors} -> {:error, errors}
    end
  end

  @doc """
  Whether a cycle for `(sec_node_id, controller, acquisition)` already exists
  in this session (in any state).
  """
  def acquisition_recorded?(sec_node_id, controller, acquisition) do
    SecantService.SecNodes.AcquisitionCycle
    |> Ash.Query.for_read(:by_acquisition, %{
      sec_node_id: sec_node_id,
      controller: controller,
      acquisition: acquisition
    })
    |> Ash.exists()
  end

  @doc "Whether the session has a recording span that has ended."
  def closed_span?(sec_node_id) do
    SecantService.SecNodes.RecordingSpan
    |> Ash.Query.filter(sec_node_id == ^sec_node_id and not is_nil(ended_at))
    |> Ash.exists()
  end

  @doc """
  Whether `(sec_node_id, controller)` has any acquisition cycle with stored
  samples (either `sample_count > 0`, chunks, or finalised channel data).
  """
  def controller_has_acquisition_data?(sec_node_id, controller)
      when is_binary(sec_node_id) and is_binary(controller) do
    has_chunks =
      from(ch in SecantService.SecNodes.AcquisitionChannelChunk,
        where: ch.cycle_id == parent_as(:cycle).id,
        select: 1
      )

    has_data =
      from(cd in SecantService.SecNodes.AcquisitionChannelData,
        where: cd.cycle_id == parent_as(:cycle).id,
        select: 1
      )

    query =
      from(c in SecantService.SecNodes.AcquisitionCycle,
        as: :cycle,
        where:
          c.sec_node_id == ^sec_node_id and c.controller == ^controller and
            ((not is_nil(c.sample_count) and c.sample_count > 0) or
               exists(has_chunks) or exists(has_data)),
        select: 1,
        limit: 1
      )

    SecantService.Repo.exists?(query)
  end

  def controller_has_acquisition_data?(_sec_node_id, _controller), do: false

  @doc """
  Cycles that need chunk finalisation or chunk cleanup: any cycle that still
  has rows in `acquisition_channel_chunks`, plus any `:pending` incremental
  cycle (`acquisition` is not nil).

  Returns `{:ok, [%{id, sec_node_id, session_state, controller, state,
  updated_at}]}` (optionally filtered to one `sec_node_id`); `session_state` is
  the state of the cycle's session.
  """
  def cycles_needing_finalisation(opts \\ []) do
    sec_node_id = Keyword.get(opts, :sec_node_id)

    has_chunks =
      from(ch in SecantService.SecNodes.AcquisitionChannelChunk,
        where: ch.cycle_id == parent_as(:cycle).id,
        select: 1
      )

    query =
      from(c in SecantService.SecNodes.AcquisitionCycle,
        as: :cycle,
        join: s in SecNode,
        on: s.uuid == c.sec_node_id,
        where: exists(has_chunks) or (c.state == :pending and not is_nil(c.acquisition)),
        select: %{
          id: c.id,
          sec_node_id: c.sec_node_id,
          session_state: s.state,
          controller: c.controller,
          state: c.state,
          updated_at: c.updated_at
        },
        order_by: [asc: c.inserted_at]
      )

    query =
      if sec_node_id,
        do: from(c in query, where: c.sec_node_id == ^sec_node_id),
        else: query

    {:ok, SecantService.Repo.all(query)}
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  @doc "Queue schema resolution for a stored node now."
  def run_resolve_schemata(%SecNode{} = node), do: AshOban.run_trigger(node, :resolve_schemata)

  @doc "Returns the `started_at` timestamp of the session owning `parameter`."
  def parameter_session_started_at(%SecantService.SecNodes.Parameter{} = parameter) do
    Ash.load!(parameter, :session_started_at).session_started_at
  end

  # how far back a state at a time is looked for first: about one chunk
  @recent_days 1

  @doc """
  The newest stored reading of each of the given parameters, as
  `%{parameter_id => reading}`; ties on the timestamp go to the last one
  stored.

  With `at: datetime` (option), the newest reading at or before that time,
  however old: parameter ids belong to one session, and a node stamps a rarely
  changing parameter with the time of its last change, which can lie before the
  session started. The day before `at` is read first, since a query without a
  lower bound is planned over every chunk, which takes longer than running it.
  A second query looks for the parameters without a reading in that day.

  `known: {datetime, readings}` gives the result for the same parameters at
  another time, and saves that second query where it settles what the reading
  is, as between the steps of a timeline.

  Each is one query, a `LIMIT 1` per parameter (lateral join), so Postgres walks the
  primary key `(parameter_id, timestamp, id)` backwards and TimescaleDB decompresses
  only that parameter's segment, however long the history is. Plain Ecto on
  the resource's schema, because Ash queries can't express a lateral join.
  """
  def latest_readings(parameter_ids, opts \\ [])

  def latest_readings([], _opts), do: %{}

  def latest_readings(parameter_ids, opts) do
    case Keyword.get(opts, :at) do
      nil ->
        parameter_ids |> latest_readings_query() |> run_lateral()

      at ->
        since = DateTime.add(at, -@recent_days, :day)
        recent = parameter_ids |> latest_readings_query(at: at, since: since) |> run_lateral()
        rest = Enum.reject(parameter_ids, &is_map_key(recent, &1))
        {held, unknown} = held(rest, at, since, Keyword.get(opts, :known))

        older =
          if unknown == [],
            do: %{},
            else: unknown |> latest_readings_query(at: at) |> run_lateral()

        recent |> Map.merge(held) |> Map.merge(older)
    end
  end

  # Of parameters `ids` without a reading in `since..at`: the readings that the
  # result at another time settles, and the ids that it does not.
  defp held(ids, _at, _since, nil), do: {%{}, ids}

  defp held(ids, at, since, {known_at, known}) do
    # nothing was read between the two times, so what held then holds now
    later? = DateTime.compare(at, known_at) != :lt
    settled? = not later? or DateTime.compare(known_at, since) != :lt

    {held, unknown} =
      Enum.reduce(ids, {%{}, []}, fn id, {held, unknown} ->
        reading = known[id]

        cond do
          not settled? -> {held, [id | unknown]}
          # none by the later time, so none by the earlier one
          reading == nil -> {held, unknown}
          later? or not_after?(reading, at) -> {Map.put(held, id, reading), unknown}
          true -> {held, [id | unknown]}
        end
      end)

    {held, Enum.reverse(unknown)}
  end

  defp not_after?(reading, at), do: DateTime.compare(reading.timestamp, at) != :gt

  @doc false
  # the queries of `latest_readings/2`, for EXPLAIN in the performance test
  def latest_readings_query(parameter_ids, opts \\ []) do
    newest =
      case Keyword.get(opts, :at) do
        nil ->
          from(r in Reading,
            where: r.parameter_id == parent_as(:param).id,
            order_by: [desc: r.timestamp, desc: r.id],
            limit: 1
          )

        %DateTime{} = at ->
          from(r in Reading,
            where: r.parameter_id == parent_as(:param).id and r.timestamp <= ^at,
            order_by: [desc: r.timestamp, desc: r.id],
            limit: 1
          )
      end

    newest =
      case Keyword.get(opts, :since) do
        nil -> newest
        %DateTime{} = since -> from(r in newest, where: r.timestamp > ^since)
      end

    lateral(parameter_ids, newest)
  end

  @doc """
  The oldest stored reading of each of the given parameters, as
  `%{parameter_id => reading}`, the counterpart of `latest_readings/1` (one
  query, a `LIMIT 1` per parameter on the primary key).
  """
  def first_readings([]), do: %{}

  def first_readings(parameter_ids), do: parameter_ids |> first_readings_query() |> run_lateral()

  @doc false
  def first_readings_query(parameter_ids) do
    oldest =
      from(r in Reading,
        where: r.parameter_id == parent_as(:param).id,
        order_by: [asc: r.timestamp, asc: r.id],
        limit: 1
      )

    lateral(parameter_ids, oldest)
  end

  defp lateral(parameter_ids, per_parameter) do
    from(p in fragment("SELECT unnest(?::bigint[]) AS id", ^parameter_ids),
      as: :param,
      inner_lateral_join: r in subquery(per_parameter),
      on: true,
      select: r
    )
  end

  defp run_lateral(query),
    do: query |> SecantService.Repo.all() |> Map.new(&{&1.parameter_id, &1})

  @doc """
  Inserts readings (rows from `Reading.Storage.to_row/4`) in one statement.
  Returns the `Ash.BulkResult`.

  Authorization and notifications are off: this is the node services
  recording what the node reported, and readings have no notifiers. One
  batch per call: about 20% less time per row than the defaults.
  """
  def insert_readings(rows) do
    Ash.bulk_create(rows, Reading, :create,
      return_errors?: true,
      stop_on_error?: false,
      return_records?: false,
      authorize?: false,
      notify?: false,
      # all or nothing per call: a write killed midway leaves no rows behind,
      # so NodeDBWriter can send the rows again
      transaction: :batch,
      # Kernel. because the domain defines its own max/…
      batch_size: Kernel.max(length(rows), 1)
    )
  end
end
