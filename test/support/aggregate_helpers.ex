defmodule SecantService.AggregateHelpers do
  @moduledoc """
  Helpers for testing the continuous aggregates over `readings`.

  `refresh_continuous_aggregate` cannot run inside a transaction, so these
  tests can't use the sandbox: `unboxed/1` runs a block on a real
  connection, and what it writes stays in the test database. Every SEC node
  a test creates through `parameter!/1` is deleted again in `on_exit`, and
  the views are refreshed once more so they hold none of its buckets.

  The views' refresh policies also run on the test database.
  `setup_aggregates/1`, as a `setup_all` callback, pauses them for the test
  module, so only the tests' own refreshes change the views. It also removes
  the chunks they fill, and SEC nodes a killed earlier run left behind, so
  only one run of these tests may use a database at a time.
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

  @doc """
  `setup_all` callback: deletes SEC nodes left by an earlier run that was
  killed before its `on_exit`, and pauses the aggregates' policy jobs until
  the test module is done.
  """
  def setup_aggregates(_context) do
    # first, so that they run again whatever fails below; also those that a
    # killed run left paused
    jobs = unboxed(&policy_jobs/0)
    on_exit(fn -> unboxed(fn -> schedule!(jobs, true) end) end)

    unboxed(fn ->
      schedule!(jobs, false)
      Repo.query!("DELETE FROM sec_nodes WHERE equipment_id LIKE 'aggregates\\_%'")
      Enum.each(AggregateViews.views(), &refresh!/1)
      drop_chunks!()
    end)

    # runs before the one above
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

  # The chunks these tests filled are empty but stay, and each run starts where
  # the views' watermark ended. Hundreds of them slow every query on `readings`.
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

  @doc """
  A parameter with `datainfo` on a new SEC node, deleted with its readings
  in `on_exit`. Call it inside `unboxed/1`.

  All nodes created in a test share one `on_exit` callback so the continuous
  aggregate views refresh once per test rather than once per parameter.
  """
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

  @doc """
  Inserts `count` readings of `param`, `step_s` seconds apart from `start`,
  with values from `value_fun`; returns them as `{value, time}`.
  """
  def seed(param, %DateTime{} = start, count, step_s, value_fun) do
    readings =
      for i <- 0..(count - 1), do: {value_fun.(i), DateTime.add(start, i * step_s, :second)}

    insert!(param, readings)
    readings
  end

  @doc """
  A whole hour strictly after `after_time` (or after `reading_numbers_1m`'s
  watermark when omitted) and after 2032, so buckets are never materialized
  by earlier tests.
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

  @doc """
  Inserts one reading with SQL, for values the storage helper doesn't
  produce, such as NaN: `insert_sql!(parameter, "value_float", "'NaN'::float8", at)`.
  `column` and `sql_value` are SQL, so pass only literals from the test.
  """
  def insert_sql!(parameter, column, sql_value, %DateTime{} = at) do
    Repo.query!(
      ~s|INSERT INTO readings (parameter_id, "timestamp", #{column}, qualifiers) | <>
        "VALUES ($1, $2, #{sql_value}, '{}')",
      [parameter.id, DateTime.to_naive(at)]
    )

    :ok
  end

  @doc """
  Refreshes a continuous aggregate, over its whole range or over
  `[from, to)` (`DateTime`s, aligned to its buckets).

  In one batch: by default a manual refresh materializes every 10 buckets on
  their own (see `SecantService.SecNodes.Reading`), which took 2 s for 72 h
  of readings 5 minutes apart instead of 30 ms. It still refreshes only what
  was invalidated.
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
