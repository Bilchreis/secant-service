defmodule SecantService.SecNodes.LatestReadingsBenchTest do
  @moduledoc """
  The state query of the historical system views on a weeks-long session in
  compressed chunks: 21 one-day chunks, 25 parameters with a reading every
  10 s (about 4.5 M rows) and 5 that last changed on day 1. The state at a
  time on day 20 must take under 100 ms, touch under 2 000 shared buffers and
  decompress under 30 000 rows (design.md, *Query count*); so must the
  mount's queries.

  Excluded by default; run with `mix test --only timescale_bench`.
  """
  use SecantService.DataCase, async: false

  alias Ecto.Adapters.SQL
  alias SecantService.Repo
  alias SecantService.SecNodes

  @moduletag :timescale_bench
  @moduletag timeout: 600_000

  @day 86_400
  @start ~U[2026-01-01 00:00:00Z]

  setup do
    {node, first} = node_with_parameter(name: "p0")
    module_id = first.module_id

    params =
      [first] ++ for i <- 1..29, do: generate(parameter(name: "p#{i}", module_id: module_id))

    {busy, sparse} = Enum.split(params, 25)
    busy_ids = Enum.map(busy, & &1.id)

    # 25 parameters, a reading every 10 s for 21 days
    Repo.query!(
      """
      INSERT INTO readings (parameter_id, timestamp, value_float)
      SELECT p, $2::timestamptz + make_interval(secs => s), random()
      FROM unnest($1::bigint[]) AS p, generate_series(0, $3, 10) AS s
      """,
      [busy_ids, @start, 21 * @day - 1],
      timeout: :infinity
    )

    # 5 parameters that changed on day 1 only
    for p <- sparse do
      Repo.query!(
        "INSERT INTO readings (parameter_id, timestamp, value_float) VALUES ($1, $2, 1.0)",
        [p.id, DateTime.add(@start, 3_600)]
      )
    end

    Repo.query!(
      "SELECT compress_chunk(c, if_not_compressed => true) FROM show_chunks('readings') c",
      [],
      timeout: :infinity
    )

    Repo.query!("ANALYZE readings", [], timeout: :infinity)
    %{node: node, ids: Enum.map(params, & &1.id)}
  end

  defp explain(query) do
    {sql, params} = SQL.to_sql(:all, Repo, query)
    %{rows: [[[plan]]]} = Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> sql, params)
    plan
  end

  defp nodes(%{"Plans" => children} = node), do: [node | Enum.flat_map(children, &nodes/1)]
  defp nodes(node), do: [node]

  defp decompressed_rows(plan) do
    plan["Plan"]
    |> nodes()
    |> Enum.filter(&(&1["Custom Plan Provider"] in ["DecompressChunk", "ColumnarScan"]))
    |> Enum.map(&((&1["Actual Rows"] || 0) * (&1["Actual Loops"] || 1)))
    |> Enum.sum()
  end

  defp buffers(plan), do: plan["Plan"]["Shared Hit Blocks"] + plan["Plan"]["Shared Read Blocks"]

  defp report(name, plan) do
    IO.puts(
      "#{name}: #{plan["Execution Time"]} ms, #{buffers(plan)} buffers, " <>
        "#{decompressed_rows(plan)} decompressed rows"
    )

    plan
  end

  defp assert_criteria(plan) do
    assert plan["Execution Time"] < 100
    assert buffers(plan) < 2_000
    assert decompressed_rows(plan) < 30_000
  end

  test "the state on day 20 of a compressed three-week session", %{ids: ids} do
    at = DateTime.add(@start, 19 * @day + 12 * 3_600)

    # warm the catalog caches once, then measure
    SecNodes.latest_readings(ids, at: at)
    plan = report("state at day 20", explain(SecNodes.latest_readings_query(ids, at: at)))
    assert_criteria(plan)

    readings = SecNodes.latest_readings(ids, at: at)
    assert map_size(readings) == 30
  end

  test "the mount's newest and first readings", %{ids: ids} do
    SecNodes.latest_readings(ids)
    assert_criteria(report("newest readings", explain(SecNodes.latest_readings_query(ids))))
    assert_criteria(report("first readings", explain(SecNodes.first_readings_query(ids))))
  end
end
