defmodule SecantService.AggregateHelpers do
  @moduledoc """
  Helpers for testing continuous aggregates over `readings`.

  `refresh_continuous_aggregate` cannot run inside a transaction, so tests use
  `unboxed/1` against the real test DB and delete nodes created via `parameter!/1`
  in `on_exit`. `setup_aggregates/1` (`setup_all`) pauses policy jobs and cleans
  leftover nodes/chunks, so only one run may use the DB at a time.
  """

  import ExUnit.Callbacks, only: [on_exit: 1, on_exit: 2]

  alias Ecto.Adapters.SQL.Sandbox
  alias SecantService.PlotDB.Aggregates
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.AggregateViews
  alias SecantService.SecNodes.Reading.Storage

  @doc "Runs `fun` on a connection outside the sandbox."
  def unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  @doc "`setup_all` callback: pauses aggregate policy jobs and cleans leftover nodes/chunks."
  def setup_aggregates(_context) do
    # first, so that the jobs run again whatever fails below; also those a killed run left paused
    jobs = unboxed(&policy_jobs/0)
    on_exit(fn -> unboxed(fn -> schedule!(jobs, true) end) end)

    unboxed(fn ->
      schedule!(jobs, false)
      Repo.query!("DELETE FROM sec_nodes WHERE equipment_id LIKE 'aggregates\\_%'")
      Enum.each(AggregateViews.views(), &refresh!/1)
      drop_chunks!()
    end)

    # LIFO: drops chunks before re-enabling policy jobs above
    on_exit(fn -> unboxed(&drop_chunks!/0) end)
    :ok
  end

  defp policy_jobs do
    %{rows: rows} =
      Repo.query!("""
      SELECT j.job_id FROM timescaledb_information.jobs j
      JOIN timescaledb_information.continuous_aggregates c
        ON c.view_schema = j.hypertable_schema AND c.view_name = j.hypertable_name
      """)

    List.flatten(rows)
  end

  defp schedule!(jobs, scheduled?) do
    Enum.each(
      jobs,
      &Repo.query!("SELECT (alter_job($1, scheduled => $2)).job_id", [&1, scheduled?])
    )
  end

  # drop empty future chunks left by earlier runs so they don't slow queries on readings
  defp drop_chunks! do
    from = ~N[2028-01-01 00:00:00]

    %{rows: [[foreign?]]} =
      Repo.query!(~s|SELECT EXISTS (SELECT 1 FROM readings WHERE "timestamp" >= $1)|, [from])

    if foreign?,
      do: raise("readings from 2028 on that these tests did not write; drop the test database")

    for relation <- ["readings" | AggregateViews.views()] do
      Repo.query!(
        "SELECT drop_chunks($1::text::regclass, newer_than => $2::timestamp)",
        [relation, from]
      )
    end
  end

  @doc "Creates a parameter on a new SEC node (call inside `unboxed/1`); cleaned up once per test in `on_exit`."
  def parameter!(datainfo) do
    {_node, parameter} =
      SecantService.Generators.node_with_parameter(
        node: [equipment_id: "aggregates_#{System.unique_integer([:positive])}"],
        datainfo: datainfo
      )

    on_exit({__MODULE__, :cleanup}, fn ->
      unboxed(fn ->
        Repo.query!("DELETE FROM sec_nodes WHERE equipment_id LIKE 'aggregates\\_%'")
        Enum.each(AggregateViews.views(), &refresh!/1)
      end)
    end)

    parameter
  end

  @doc "Inserts `count` readings `step_s` seconds apart from `start`; returns `[{value, time}]`."
  def seed(param, %DateTime{} = start, count, step_s, value_fun) do
    readings =
      for i <- 0..(count - 1), do: {value_fun.(i), DateTime.add(start, i * step_s, :second)}

    insert!(param, readings)
    readings
  end

  @doc """
  A whole hour strictly after `after_time` (or `reading_numbers_1m`'s watermark) and after 2032, so that no
  earlier test has materialized its buckets.
  """
  def fresh_start(after_time \\ :watermark, offset_hours \\ 1) do
    base =
      case after_time do
        :watermark -> Aggregates.materialized_until("reading_numbers_1m")
        t -> t
      end

    t =
      if base && DateTime.after?(base, ~U[2032-01-01 00:00:00Z]),
        do: base,
        else: ~U[2032-01-01 00:00:00Z]

    %{DateTime.add(t, offset_hours, :hour) | minute: 0, second: 0, microsecond: {0, 6}}
  end

  @doc "Inserts `{value, %DateTime{}}` readings the way the app stores them."
  def insert!(parameter, readings) do
    rows = Enum.map(readings, fn {value, at} -> Storage.to_row(value, parameter, at, %{}) end)
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)
    :ok
  end

  @doc "Inserts a reading with raw SQL literals (e.g. NaN) that `Storage.to_row/4` cannot produce."
  def insert_sql!(parameter, column, sql_value, %DateTime{} = at) do
    Repo.query!(
      ~s|INSERT INTO readings (parameter_id, "timestamp", #{column}, qualifiers) | <>
        "VALUES ($1, $2, #{sql_value}, '{}')",
      [parameter.id, DateTime.to_naive(at)]
    )

    :ok
  end

  @doc """
  Refreshes a continuous aggregate over its whole range or `[from, to)`
  (bucket-aligned `DateTime`s). In a single batch, as by default every 10 buckets are materialized on their
  own, which takes many times as long.
  """
  def refresh!(view, from \\ nil, to \\ nil) when is_binary(view) do
    Repo.query!(
      "CALL refresh_continuous_aggregate($1::text::regclass, $2::timestamp, $3::timestamp, " <>
        ~s|options => '{"buckets_per_batch": 0}')|,
      [view, from && DateTime.to_naive(from), to && DateTime.to_naive(to)]
    )

    :ok
  end

  @doc "A view's rows for a parameter, as maps, ordered by its group key."
  def rows(view, parameter) do
    %{columns: columns, rows: rows} =
      Repo.query!("SELECT * FROM #{view} WHERE parameter_id = $1 ORDER BY 1, 2, 3, 4", [
        parameter.id
      ])

    Enum.map(rows, fn row -> columns |> Enum.zip(row) |> Map.new() end)
  end
end
