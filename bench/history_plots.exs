# Benchmarks the historical plots on long recordings: what the server does from the
# database query to the JSON it pushes to the browser.
#
#     MIX_ENV=test mix run --no-start bench/history_plots.exs
#
# Runs in the test env against its own database, which the first run creates, migrates and seeds;
# later runs reuse it (another size seeds another recording). It measures per type:
#
#   initial load         `PlotDB.init/2` and the JSON of its option, as the history view opens a plot
#   db: window           the thinning query alone, over the whole recording
#   build option         the chart option from an already loaded window
#   encode               the JSON of that option
#   zoom 10% / 30 min    a `fetch-chart-window` event, thinned / short enough to come back raw
#
# Environment variables (defaults in `HistoryBench.Config`):
#
#   BENCH_HOURS         length of each recording
#   BENCH_INTERVAL_MS   time between readings
#   BENCH_ARRAY_LEN     elements per array reading, at most 100
#   BENCH_WIDE_LEN      elements of the aggregates section's array; over 100 only its length is aggregated
#   BENCH_STORAGE       raw | compressed | both: chunks as rows or in the columnstore
#   BENCH_DTYPES        comma separated subset of double,int,array,struct
#   BENCH_JOBS          comma separated substrings of the job names
#   BENCH_TIME, BENCH_WARMUP, BENCH_MEMORY_TIME   seconds per job
#   BENCH_PROFILE       eprof | fprof | cprof | tprof: profiles each job after measuring it
#   BENCH_EXPLAIN=1     prints EXPLAIN (ANALYZE, BUFFERS) of the slowest query of each step
#   BENCH_SAVE, BENCH_LOAD   path prefix of the results to save, and to compare with
#   BENCH_DB            database name
#   BENCH_RESEED=1      seeds this size's recording again
#   BENCH_AGGREGATES=0, BENCH_PLOTS=0   skip that section

defmodule HistoryBench.Config do
  @moduledoc false

  def get do
    %{
      hours: int("BENCH_HOURS", 72),
      interval_ms: int("BENCH_INTERVAL_MS", 1000),
      array_len: int("BENCH_ARRAY_LEN", 50),
      storage: storage(System.get_env("BENCH_STORAGE", "both")),
      dtypes: list("BENCH_DTYPES", ~w(double int array struct)),
      jobs: list("BENCH_JOBS", nil),
      time: int("BENCH_TIME", 5),
      warmup: int("BENCH_WARMUP", 1),
      memory_time: int("BENCH_MEMORY_TIME", 1),
      profile: profile(System.get_env("BENCH_PROFILE")),
      explain?: System.get_env("BENCH_EXPLAIN") == "1",
      save: System.get_env("BENCH_SAVE"),
      load: System.get_env("BENCH_LOAD"),
      database: System.get_env("BENCH_DB", "secant_service_bench"),
      reseed?: System.get_env("BENCH_RESEED") == "1",
      aggregates?: System.get_env("BENCH_AGGREGATES", "1") != "0",
      plots?: System.get_env("BENCH_PLOTS", "1") != "0",
      wide_len: int("BENCH_WIDE_LEN", 100)
    }
  end

  defp int(name, default), do: name |> System.get_env(to_string(default)) |> String.to_integer()

  defp list(name, default) do
    case System.get_env(name) do
      nil -> default
      value -> value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
    end
  end

  defp storage("both"), do: [:raw, :compressed]
  defp storage("raw"), do: [:raw]
  defp storage("compressed"), do: [:compressed]

  defp profile(nil), do: false
  defp profile(""), do: false
  defp profile(name) when name in ~w(eprof fprof cprof tprof), do: String.to_atom(name)
end

defmodule HistoryBench.Setup do
  @moduledoc false

  alias SecantService.Repo
  alias SecantService.SecNodes.Module

  require Ash.Query

  @struct_datainfo %{
    "type" => "struct",
    "members" => %{
      "temperature" => %{"type" => "double", "unit" => "K"},
      "pressure" => %{"type" => "double", "unit" => "mbar"},
      "flow" => %{"type" => "double", "unit" => "ml/min"},
      "mode" => %{
        "type" => "enum",
        "members" => %{"idle" => 0, "ramp" => 1, "hold" => 2, "cool" => 3}
      },
      "count" => %{"type" => "int", "min" => 0, "max" => 1000}
    }
  }

  # rows per INSERT to show progress and avoid oversized statements
  @batch 100_000

  def start(config) do
    repo_config =
      :secant_service
      |> Application.fetch_env!(Repo)
      |> Keyword.merge(
        database: config.database,
        # production pool instead of test sandbox
        pool: DBConnection.ConnectionPool,
        pool_size: 10,
        # wide-array aggregates read ~29,000 buckets
        timeout: 120_000,
        log: false
      )

    Application.put_env(:secant_service, Repo, repo_config)

    case Repo.__adapter__().storage_up(repo_config) do
      :ok -> IO.puts("Created database #{config.database}")
      {:error, :already_up} -> :ok
      {:error, reason} -> raise "could not create #{config.database}: #{inspect(reason)}"
    end

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Repo, &Ecto.Migrator.run(&1, :up, all: true, log: false))

    {:ok, _} = Application.ensure_all_started(:secant_service)
    Logger.configure(level: :warning)

    # disable background compression/refresh jobs so the bench controls storage
    Repo.query!("CALL remove_columnstore_policy('readings', if_exists => true)")

    Repo.query!("""
    SELECT (alter_job(j.job_id, scheduled => false)).job_id
    FROM timescaledb_information.jobs j
    JOIN timescaledb_information.continuous_aggregates c
      ON c.view_schema = j.hypertable_schema AND c.view_name = j.hypertable_name
    WHERE j.scheduled
    """)
  end

  def datainfo("double"), do: %{"type" => "double", "unit" => "K"}
  def datainfo("int"), do: %{"type" => "int", "min" => 0, "max" => 100}

  def datainfo("array"),
    do: %{"type" => "array", "members" => %{"type" => "double", "unit" => "V"}, "maxlen" => 100}

  def datainfo("struct"), do: @struct_datainfo

  @doc "The recording's modules by type, seeded unless already there."
  def recording(config) do
    readings = div(config.hours * 3_600_000, config.interval_ms)

    equipment_id =
      "history_bench_#{config.hours}h_#{config.interval_ms}ms_a#{config.array_len}"

    node =
      SecantService.SecNodes.SecNode
      |> Ash.Query.filter(equipment_id == ^equipment_id)
      |> Ash.read_one!()

    node = node || create_node(equipment_id, config)
    t0 = node.inserted_at

    modules =
      Module
      |> Ash.Query.filter(sec_node_id == ^node.uuid)
      |> Ash.Query.load(:parameters)
      |> Ash.read!()
      |> Map.new(&{&1.name, &1})

    for dtype <- config.dtypes, into: %{} do
      module = Map.fetch!(modules, dtype)
      [param] = module.parameters
      seed(dtype, param, t0, readings, config)
      {dtype, %{module: module, param: param, t0: t0, readings: readings}}
    end
  end

  defp create_node(equipment_id, config) do
    node = Ash.Generator.generate(SecantService.Generators.sec_node(equipment_id: equipment_id))

    for dtype <- ~w(double int array struct) do
      module =
        Ash.Generator.generate(
          SecantService.Generators.sec_module(
            sec_node_id: node.uuid,
            name: dtype,
            interface_classes: ["Readable"]
          )
        )

      Ash.Generator.generate(
        SecantService.Generators.parameter(module_id: module.id, datainfo: datainfo(dtype))
      )
    end

    # align session start with recording start (plot_start_ms/1 uses inserted_at)
    span_ms = config.hours * 3_600_000

    t0 =
      DateTime.utc_now()
      |> DateTime.add(-span_ms, :millisecond)
      |> DateTime.truncate(:second)

    Repo.query!("UPDATE sec_nodes SET inserted_at = $1 WHERE uuid = $2", [
      DateTime.to_naive(t0),
      Ecto.UUID.dump!(node.uuid)
    ])

    %{node | inserted_at: t0}
  end

  defp seed(dtype, param, t0, readings, config) do
    %{rows: [[stored]]} =
      Repo.query!("SELECT count(*) FROM readings WHERE parameter_id = $1", [param.id])

    if stored != readings or config.reseed? do
      Repo.query!("DELETE FROM readings WHERE parameter_id = $1", [param.id], timeout: :infinity)
      IO.write("Seeding #{readings} #{dtype} readings ")
      {column, expr} = value_sql(dtype, config.array_len)

      sql = """
      INSERT INTO readings (parameter_id, timestamp, #{column}, qualifiers)
      SELECT $1, $2::timestamp + ($3::bigint * i) * interval '1 millisecond', #{expr}, '{}'::jsonb
      FROM generate_series($4::bigint, $5::bigint) AS i
      """

      for first <- 0..(readings - 1)//@batch do
        last = min(first + @batch, readings) - 1

        Repo.query!(
          sql,
          [param.id, DateTime.to_naive(t0), config.interval_ms, first, last],
          timeout: :infinity
        )

        IO.write(".")
      end

      Repo.query!("ANALYZE readings", [], timeout: :infinity)
      IO.puts(" done")
    end
  end

  @doc "Seeds (unless present) a `config.wide_len`-element array with 1 reading/min."
  def wide_array(config) do
    equipment_id = "aggregates_bench_#{config.hours}h_wide#{config.wide_len}"
    readings = config.hours * 60

    node =
      SecantService.SecNodes.SecNode
      |> Ash.Query.filter(equipment_id == ^equipment_id)
      |> Ash.read_one!()

    {node, param} =
      case node do
        nil ->
          node =
            Ash.Generator.generate(SecantService.Generators.sec_node(equipment_id: equipment_id))

          module =
            Ash.Generator.generate(
              SecantService.Generators.sec_module(sec_node_id: node.uuid, name: "wide")
            )

          param =
            Ash.Generator.generate(
              SecantService.Generators.parameter(
                module_id: module.id,
                datainfo: %{
                  "type" => "array",
                  "members" => %{"type" => "double"},
                  "maxlen" => config.wide_len
                }
              )
            )

          t0 =
            DateTime.utc_now() |> DateTime.add(-config.hours, :hour) |> DateTime.truncate(:second)

          Repo.query!("UPDATE sec_nodes SET inserted_at = $1 WHERE uuid = $2", [
            DateTime.to_naive(t0),
            Ecto.UUID.dump!(node.uuid)
          ])

          {%{node | inserted_at: t0}, param}

        node ->
          [module] =
            Module
            |> Ash.Query.filter(sec_node_id == ^node.uuid)
            |> Ash.Query.load(:parameters)
            |> Ash.read!()

          {node, hd(module.parameters)}
      end

    t0 = node.inserted_at
    seed_wide(param, t0, readings, config)
    %{param: param, t0: t0, readings: readings}
  end

  defp seed_wide(param, t0, readings, config) do
    %{rows: [[stored]]} =
      Repo.query!("SELECT count(*) FROM readings WHERE parameter_id = $1", [param.id])

    if stored != readings or config.reseed? do
      Repo.query!("DELETE FROM readings WHERE parameter_id = $1", [param.id], timeout: :infinity)
      IO.write("Seeding #{readings} readings of a #{config.wide_len}-element array ... ")

      Repo.query!(
        """
        INSERT INTO readings (parameter_id, timestamp, value_float_array, qualifiers)
        SELECT $1, $2::timestamp + i * interval '1 minute',
          ARRAY(SELECT sin(i / 60.0 + k / 50.0) * 10 + random() FROM generate_series(1, $3) AS k),
          '{}'::jsonb
        FROM generate_series(0, $4::bigint - 1) AS i
        """,
        [param.id, DateTime.to_naive(t0), config.wide_len, readings],
        timeout: :infinity
      )

      IO.puts("done")
    end
  end

  # waves with noise so thinning has extremes to keep; i is the reading's index
  defp value_sql("double", _len), do: {"value_float", "sin(i / 600.0) * 10 + random()"}

  defp value_sql("int", _len),
    do: {"value_int", "((i / 30) % 90 + floor(random() * 10))::bigint"}

  defp value_sql("array", len) do
    {"value_float_array",
     "ARRAY(SELECT sin(i / 600.0 + k / 5.0) * 10 + random() FROM generate_series(1, #{len}) AS k)"}
  end

  # structs are stored wrapped in %{"value" => ...}
  defp value_sql("struct", _len) do
    {"value_json",
     """
     jsonb_build_object('value', jsonb_build_object(
       'temperature', sin(i / 600.0) * 10 + 290 + random(),
       'pressure', 1000 + cos(i / 900.0) * 50 + random(),
       'flow', random() * 5,
       'mode', (i / 1800) % 4,
       'count', i % 1000
     ))
     """}
  end

  def set_storage(storage) do
    IO.write("Moving the readings to #{storage} storage ... ")

    sql =
      case storage do
        :raw ->
          "SELECT decompress_chunk(c, if_compressed => true) FROM show_chunks('readings') c"

        :compressed ->
          "SELECT compress_chunk(c, if_not_compressed => true) FROM show_chunks('readings') c"
      end

    Repo.query!(sql, [], timeout: :infinity)
    Repo.query!("ANALYZE readings", [], timeout: :infinity)
    IO.puts("done")
  end
end

defmodule HistoryBench.Steps do
  @moduledoc false

  alias SecantService.PlotDB
  alias SecantService.PlotDB.DTypePlot
  alias SecantService.PlotDB.DTypes.ArrayHeatmap
  alias SecantService.PlotDB.DTypes.Enum, as: EnumDType
  alias SecantService.PlotDB.DTypes.Scalar
  alias SecantService.PlotDB.DTypes.Struct
  alias SecantService.PlotDB.History

  @json Phoenix.json_library()

  def initial_load(%{module: module}) do
    plot = PlotDB.init(module, :historical)
    @json.encode_to_iodata!(%{option: plot.option})
  end

  def plot(%{module: module}), do: PlotDB.init(module, :historical)

  def encode(plot), do: @json.encode_to_iodata!(%{option: plot.option})

  def window(%{param: param, from_ms: from_ms}),
    do: History.window(param, from_ms, nil)

  # `PlotDB.TimePlot.build/2` after its fetch
  def build_option(%{param: param}, %{values: val, timestamps: ts}) do
    datainfo = param.datainfo

    case DTypePlot.for_datainfo(datainfo) do
      ArrayHeatmap ->
        ArrayHeatmap.heatmap_option(
          [ArrayHeatmap.heatmap_series(ts, val)],
          ArrayHeatmap.max_len(val),
          ArrayHeatmap.unit(datainfo),
          :historical,
          name: param.name
        )

      Struct ->
        Struct.build_struct_option("value", ts, val, datainfo, :historical)

      EnumDType ->
        members = datainfo["members"] || %{}

        [EnumDType.enum_series("value", ts, val, members)]
        |> EnumDType.enum_timeseries_option(members, :historical)

      Scalar ->
        [Scalar.scalar_line_series("value", ts, val)]
        |> Scalar.timeseries_option(datainfo["unit"], :historical)
    end
  end

  # the window lies after the session start, so no held reading is added
  def zoom(%{param: param, plot: plot}, {from_ms, to_ms}) do
    window = History.window(param, from_ms, to_ms)
    datapoints = Enum.zip(window.values, window.timestamps)
    updates = PlotDB.trace_updates(plot, datapoints, param.name)

    History.coarsest([window])
    |> Map.merge(updates)
    |> Map.merge(%{from: from_ms, to: to_ms, req: 1})
    |> @json.encode_to_iodata!()
  end
end

defmodule HistoryBench.Aggregates do
  @moduledoc false

  alias HistoryBench.Breakdown
  alias SecantService.PlotDB.Aggregates
  alias SecantService.PlotDB.History
  alias SecantService.Repo
  alias SecantService.SecNodes.Reading.AggregateViews

  @bucket_ms 15 * 60_000

  def run(config, recording, wide) do
    IO.puts("\n== Aggregates ==\n")

    for view <- AggregateViews.views() do
      {us, _} =
        :timer.tc(fn ->
          # match policy batching; default refresh uses 10-bucket newest-first batches
          Repo.query!(
            "CALL refresh_continuous_aggregate($1::text::regclass, NULL, NULL, options => $2)",
            [view, %{buckets_per_batch: 360, refresh_newest_first: false}],
            timeout: :infinity
          )
        end)

      IO.puts("refreshed #{String.pad_trailing(view, 26)} #{ms(us)} ms")
    end

    params =
      [{"wide", wide} | Enum.map(~w(double array struct), &{&1, recording[&1]})]
      |> Enum.reject(fn {_dtype, rec} -> rec == nil end)

    # an earlier run may have left them compressed
    set_view_storage("decompress_chunk(c, if_compressed => true)")
    uncompressed = reads(params, config)
    before = sizes()

    IO.write("\nCompressing the views ... ")
    set_view_storage("compress_chunk(c, if_not_compressed => true)")
    IO.puts("done")
    compressed = reads(params, config)
    after_ = sizes()

    IO.puts("\nview                        rows        uncompressed  compressed")

    for view <- AggregateViews.views() do
      {rows, size} = before[view]
      {_rows, compressed_size} = after_[view]

      IO.puts(
        "#{String.pad_trailing(view, 26)}  #{String.pad_leading(to_string(rows), 10)}  " <>
          "#{String.pad_leading(mb(size), 12)}  #{String.pad_leading(mb(compressed_size), 10)}"
      )
    end

    envelopes(config, params)

    IO.puts("\nnumbers/4, 15-minute buckets over #{config.hours} h (median of 5 runs)")
    IO.puts("type     buckets  uncompressed_ms  compressed_ms  queries")

    for {{dtype, n, u}, {_, _, c}} <- Enum.zip(uncompressed, compressed) do
      IO.puts(
        "#{String.pad_trailing(dtype, 7)}  #{String.pad_leading(to_string(n), 7)}  " <>
          "#{String.pad_leading(ms(u.wall_us), 15)}  #{String.pad_leading(ms(c.wall_us), 13)}  " <>
          "#{String.pad_leading(to_string(u.queries), 7)}"
      )
    end
  end

  # vacuum after (de)compressing so reads don't pay initial visibility-map cost
  defp set_view_storage(call) do
    %{rows: views} =
      Repo.query!("""
      SELECT view_name, format('%I.%I', materialization_hypertable_schema,
        materialization_hypertable_name)
      FROM timescaledb_information.continuous_aggregates WHERE compression_enabled
      """)

    for [view, hypertable] <- views do
      Repo.query!("SELECT #{call} FROM show_chunks($1::text::regclass) c", [view],
        timeout: :infinity
      )

      Repo.query!("VACUUM ANALYZE #{hypertable}", [], timeout: :infinity)
    end
  end

  defp reads(params, config) do
    for {dtype, rec} <- params do
      from = DateTime.to_unix(rec.t0, :millisecond)
      to = from + config.hours * 3_600_000

      {:ok, %{buckets: buckets}} = Aggregates.numbers(rec.param, from, to, @bucket_ms)

      timing =
        Breakdown.measure(fn ->
          _ = Aggregates.numbers(rec.param, from, to, @bucket_ms)
          nil
        end)

      {dtype, length(buckets), timing}
    end
  end

  # Raises without band rows, so that a stale or empty view can't pass for a fast one.
  defp envelopes(config, params) do
    span_ms = config.hours * 3_600_000

    cases =
      for {"double" = dtype, rec} <- params do
        from = DateTime.to_unix(rec.t0, :millisecond)
        {"#{dtype} #{config.hours} h", rec.param, from, from + span_ms}
      end

    cases =
      case Enum.find(params, &(elem(&1, 0) == "double")) do
        {_, rec} ->
          mid = DateTime.to_unix(rec.t0, :millisecond) + div(span_ms, 2)
          cases ++ [{"double 4 h", rec.param, mid - 2 * 3_600_000, mid + 2 * 3_600_000}]

        nil ->
          cases
      end

    IO.puts("\nenvelope windows against today's thinning (median of 5 runs)")
    IO.puts("case             bucket  rows    envelope_ms  queries  thinned_ms  queries")

    for {name, param, from, to} <- cases do
      window = History.window(param, from, to, envelope: true)

      unless match?(%{envelope: %{rows: [_ | _]}}, window) do
        raise "#{name}: no envelope rows; are the aggregates refreshed over the recording?"
      end

      envelope =
        Breakdown.measure(fn -> History.window(param, from, to, envelope: true) && nil end)

      thinned = Breakdown.measure(fn -> History.window(param, from, to) && nil end)

      IO.puts(
        "#{String.pad_trailing(name, 15)}  #{String.pad_leading(to_string(div(window.bucket_ms, 60_000)) <> " min", 6)}  " <>
          "#{String.pad_leading(to_string(length(window.envelope.rows)), 6)}  " <>
          "#{String.pad_leading(ms(envelope.wall_us), 11)}  #{String.pad_leading(to_string(envelope.queries), 7)}  " <>
          "#{String.pad_leading(ms(thinned.wall_us), 10)}  #{String.pad_leading(to_string(thinned.queries), 7)}"
      )
    end
  end

  defp sizes do
    %{rows: rows} =
      Repo.query!("""
      SELECT c.view_name,
        hypertable_size(format('%I.%I', c.materialization_hypertable_schema,
          c.materialization_hypertable_name)::regclass)
      FROM timescaledb_information.continuous_aggregates c
      """)

    Map.new(rows, fn [view, size] ->
      %{rows: [[count]]} = Repo.query!("SELECT count(*) FROM #{view}", [], timeout: :infinity)
      {view, {count, size}}
    end)
  end

  defp mb(bytes), do: :erlang.float_to_binary(bytes / 1_048_576, decimals: 1) <> " MB"
  defp ms(us), do: :erlang.float_to_binary(us / 1000, decimals: 1)
end

defmodule HistoryBench.Breakdown do
  @moduledoc false

  alias SecantService.Repo

  @event [:secant_service, :repo, :query]
  @runs 5

  def attach do
    :ets.new(__MODULE__, [:named_table, :public, :duplicate_bag])

    :telemetry.attach(
      __MODULE__,
      @event,
      fn _event, measurements, meta, _ ->
        if :persistent_term.get(__MODULE__, false) do
          db_us =
            [:queue_time, :query_time, :decode_time]
            |> Enum.map(&Map.get(measurements, &1, 0))
            |> Enum.sum()
            |> System.convert_time_unit(:native, :microsecond)

          :ets.insert(__MODULE__, {self(), db_us, meta.query, meta.params})
        end
      end,
      nil
    )
  end

  @doc "Median over a few runs of `fun`, which returns the JSON payload (or nil)."
  def measure(fun) do
    runs =
      for _ <- 1..@runs do
        :ets.delete_all_objects(__MODULE__)
        :persistent_term.put(__MODULE__, true)
        {wall_us, payload} = :timer.tc(fun)
        :persistent_term.put(__MODULE__, false)
        queries = :ets.lookup(__MODULE__, self())

        %{
          wall_us: wall_us,
          db_us: queries |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
          queries: length(queries),
          slowest: Enum.max_by(queries, &elem(&1, 1), fn -> nil end),
          bytes: payload && IO.iodata_length(payload)
        }
      end

    runs |> Enum.sort_by(& &1.wall_us) |> Enum.at(div(@runs, 2))
  end

  def print(rows) do
    header = ~w(type step total_ms db_ms queries elixir_ms json_ms payload_kb readings)

    lines =
      Enum.map(rows, fn r ->
        [
          r.dtype,
          r.step,
          ms(r.wall_us),
          ms(r.db_us),
          to_string(r.queries),
          ms(r.wall_us - r.db_us - (r[:json_us] || 0)),
          (r[:json_us] && ms(r.json_us)) || "-",
          (r.bytes && :erlang.float_to_binary(r.bytes / 1024, decimals: 0)) || "-",
          to_string(r.readings)
        ]
      end)

    widths =
      [header | lines]
      |> Enum.zip_with(fn col -> col |> Enum.map(&String.length/1) |> Enum.max() end)

    for line <- [header | lines] do
      line
      |> Enum.zip(widths)
      |> Enum.with_index()
      |> Enum.map_join("  ", fn
        {{cell, w}, i} when i < 2 -> String.pad_trailing(cell, w)
        {{cell, w}, _} -> String.pad_leading(cell, w)
      end)
      |> IO.puts()
    end
  end

  def explain(%{slowest: {_pid, db_us, sql, params}, dtype: dtype, step: step}) do
    IO.puts("\n--- EXPLAIN #{dtype} / #{step} (slowest query, #{ms(db_us)} ms) ---")

    %{rows: rows} =
      Repo.query!("EXPLAIN (ANALYZE, BUFFERS) " <> sql, params, timeout: :infinity)

    Enum.each(rows, fn [line] -> IO.puts(line) end)
  end

  def explain(_row), do: :ok

  defp ms(us), do: :erlang.float_to_binary(us / 1000, decimals: 1)
end

saved = fn config, storage ->
  save =
    if config.save,
      do: [save: [path: "#{config.save}-#{storage}.benchee", tag: Path.basename(config.save)]],
      else: []

  load = if config.load, do: [load: "#{config.load}-#{storage}.benchee"], else: []
  save ++ load
end

alias HistoryBench.{Aggregates, Breakdown, Config, Setup, Steps}

config = Config.get()
Setup.start(config)
recording = Setup.recording(config)
Breakdown.attach()

span_ms = config.hours * 3_600_000

IO.puts("""

Recording: #{config.hours} h, a reading every #{config.interval_ms} ms \
(#{div(span_ms, config.interval_ms)} per type), arrays of #{config.array_len}
""")

if config.aggregates? do
  Aggregates.run(config, recording, Setup.wide_array(config))
end

for storage <- if(config.plots?, do: config.storage, else: []) do
  Setup.set_storage(storage)

  inputs =
    Map.new(recording, fn {dtype, rec} ->
      from_ms = DateTime.to_unix(rec.t0, :millisecond)
      rec = Map.put(rec, :from_ms, from_ms)
      plot = Steps.plot(rec)
      window = Steps.window(rec)
      mid = from_ms + div(span_ms, 2)

      zooms = %{
        tenth: {mid - div(span_ms, 20), mid + div(span_ms, 20)},
        half_hour: {mid - 15 * 60_000, mid + 15 * 60_000}
      }

      {dtype, Map.merge(rec, %{plot: plot, window: window, zooms: zooms})}
    end)

  IO.puts("\n== Breakdown, #{storage} storage (median of 5 runs) ==\n")

  rows =
    Enum.flat_map(config.dtypes, fn dtype ->
      input = inputs[dtype]
      load = Breakdown.measure(fn -> Steps.initial_load(input) end)
      json = Breakdown.measure(fn -> Steps.encode(input.plot) end)
      zoom_tenth = Breakdown.measure(fn -> Steps.zoom(input, input.zooms.tenth) end)
      zoom_half_hour = Breakdown.measure(fn -> Steps.zoom(input, input.zooms.half_hour) end)

      zoom_readings = fn {from, to} ->
        input.param
        |> SecantService.PlotDB.History.window(from, to)
        |> Map.get(:values)
        |> length()
      end

      [
        Map.merge(load, %{
          dtype: dtype,
          step: "initial load",
          json_us: json.wall_us,
          readings: length(input.window.values)
        }),
        Map.merge(zoom_tenth, %{
          dtype: dtype,
          step: "zoom 10%",
          readings: zoom_readings.(input.zooms.tenth)
        }),
        Map.merge(zoom_half_hour, %{
          dtype: dtype,
          step: "zoom 30 min",
          readings: zoom_readings.(input.zooms.half_hour)
        })
      ]
    end)

  Breakdown.print(rows)
  IO.puts("\n(zoom rows: elixir_ms includes their JSON)")

  if config.explain?, do: Enum.each(rows, &Breakdown.explain/1)

  jobs =
    %{
      "initial load" => &Steps.initial_load/1,
      "db: window" => &Steps.window/1,
      "build option" => &Steps.build_option(&1, &1.window),
      "encode" => &Steps.encode(&1.plot),
      "zoom 10%" => &Steps.zoom(&1, &1.zooms.tenth),
      "zoom 30 min" => &Steps.zoom(&1, &1.zooms.half_hour)
    }
    |> Map.filter(fn {name, _} ->
      config.jobs == nil or Enum.any?(config.jobs, &String.contains?(name, &1))
    end)

  # a list keeps the inputs in the order given
  bench_inputs = Enum.map(config.dtypes, &{&1, inputs[&1]})

  Benchee.run(
    jobs,
    [
      title: "History plots, #{storage} storage",
      inputs: bench_inputs,
      warmup: config.warmup,
      time: config.time,
      memory_time: config.memory_time,
      profile_after: config.profile,
      formatters: [{Benchee.Formatters.Console, extended_statistics: false}]
    ] ++
      saved.(config, storage)
  )
end
