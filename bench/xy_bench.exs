defmodule SecantService.PlotDB.XYBenchTest do
  @moduledoc """
  Benchmarks x–y plot queries on a day of 10 Hz compressed readings: exact and
  as-of pairing (fail above 1.5 s; 0.7 s and 0.9 s when measured) and the start of the
  current segment (fails above 100 ms; 45 ms when measured).

  Run with `mix test bench/xy_bench.exs`.
  """
  use SecantService.DataCase, async: false

  alias SecantService.PlotDB.XY
  alias SecantService.PlotDB.XY.Quantity
  alias SecantService.Repo

  @moduletag timeout: 600_000

  @day 86_400
  @start ~U[2026-01-01 00:00:00Z]

  setup do
    {node, x} = node_with_parameter(name: "x")
    y = generate(parameter(name: "y", module_id: x.module_id))
    late = generate(parameter(name: "late", module_id: x.module_id))
    run = generate(parameter(name: "run", module_id: x.module_id, datainfo: %{"type" => "int"}))

    # `late` has its readings 0.05 s after x and y, for as-of pairing
    Repo.query!(
      """
      INSERT INTO readings (parameter_id, timestamp, value_float)
      SELECT p, $2::timestamptz + make_interval(secs => i / 10.0 + o), random()
      FROM (VALUES ($1::bigint[], 0.0::float8), ($3::bigint[], 0.05)) AS v(ids, o),
           unnest(v.ids) AS p, generate_series(0, $4) AS i
      """,
      [[x.id, y.id], @start, [late.id], 10 * @day - 1],
      timeout: :infinity
    )

    # worst case: value changes every reading (1-reading run in a day's history)
    Repo.query!(
      """
      INSERT INTO readings (parameter_id, timestamp, value_int)
      SELECT $1, $2::timestamptz + make_interval(secs => i / 10.0), i
      FROM generate_series(0, $3) AS i
      """,
      [run.id, @start, 10 * @day - 1],
      timeout: :infinity
    )

    Repo.query!(
      "SELECT compress_chunk(c, if_not_compressed => true) FROM show_chunks('readings') c",
      [],
      timeout: :infinity
    )

    Repo.query!("ANALYZE readings", [], timeout: :infinity)
    {:ok, run} = Quantity.new(run, nil, :state)
    %{node: node, x: q(x), y: q(y), late: q(late), run: run}
  end

  defp q(param) do
    {:ok, q} = Quantity.new(param, nil, :number)
    q
  end

  # matches XY.aligned/2, which disables nested loops
  defp explain({sql, params}) do
    {:ok, plan} =
      Repo.transaction(fn ->
        Repo.query!("SET LOCAL enable_nestloop = off")

        %{rows: [[[plan]]]} =
          Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> sql, params,
            timeout: :infinity
          )

        plan
      end)

    plan
  end

  defp report(name, plan) do
    buffers = plan["Plan"]["Shared Hit Blocks"] + plan["Plan"]["Shared Read Blocks"]
    IO.puts("#{name}: #{plan["Execution Time"]} ms, #{buffers} buffers")
    plan
  end

  defp day do
    start = DateTime.to_unix(@start, :microsecond)
    [from: start - 1, to: start + @day * 1_000_000]
  end

  test "a day of 10 Hz readings, paired exactly", %{x: x, y: y} do
    opts = day()
    XY.aligned([y, x], opts)
    plan = report("exact, one day", explain(XY.aligned_query([y, x], opts)))
    assert plan["Execution Time"] < 1_500
    assert length(XY.aligned([y, x], opts)) <= 20_000
  end

  test "a day of 10 Hz readings, paired as-of", %{x: x, late: late} do
    opts = Keyword.put(day(), :pair, {:asof, 1_000})
    XY.aligned([late, x], opts)
    plan = report("as-of, one day", explain(XY.aligned_query([late, x], opts)))
    assert plan["Execution Time"] < 1_500
    assert length(XY.aligned([late, x], opts)) <= 20_000
  end

  test "the start of the current run reads the run, not the parameter's history", %{run: run} do
    to = DateTime.to_unix(@start, :microsecond) + @day * 1_000_000
    XY.segment_start(run, to)
    {us, {start, _value}} = :timer.tc(fn -> XY.segment_start(run, to) end)
    IO.puts("segment start, one day of changes: #{div(us, 1000)} ms")
    assert start == to - 100_000
    assert us < 100_000
  end
end
