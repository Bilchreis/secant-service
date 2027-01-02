defmodule SecantService.PlotDB.Aggregates.Queries do
  @moduledoc false
  # The SQL of `SecantService.PlotDB.Aggregates`, built when that compiles, so
  # that its queries are fixed strings.

  alias SecantService.SecNodes.Reading.AggregateViews

  @doc "The watermark of the view named by parameter $1, in Unix microseconds."
  def watermark, do: "SELECT " <> watermark_of("$1::text")

  @doc """
  The rollup of `kind` at `tier` for a window, with the view's watermark.
  Parameters: $1 the parameter id, $2 the bucket width (interval), $3 and $4
  the window's start and end (timestamps).
  """
  def read(kind, tier) do
    view = AggregateViews.view(kind, tier)
    rollup = rollup(kind)
    keys_sql = kind |> AggregateViews.row_keys() |> Enum.join(", ")

    # the 1-hour view is built from the 1-minute one, whose watermark counts too
    until =
      case tier do
        :hour ->
          "LEAST(#{watermark_of("'#{view}'")}, #{watermark_of("'#{AggregateViews.view(kind, :minute)}'")})"

        :minute ->
          watermark_of("'#{view}'")
      end

    # The LEFT JOIN keeps the watermark when there are no buckets. `w` is
    # MATERIALIZED and read through a scalar subquery: as a join condition the
    # planner computes the watermark for every row (175 s instead of 2.5 s for
    # an array of 1000 elements).
    """
    WITH w AS MATERIALIZED (SELECT #{until} AS until),
    b AS (
      SELECT time_bucket($2::interval, bucket) AS start, #{keys_sql}, #{rollup}
      FROM #{view}
      WHERE parameter_id = $1
        AND bucket >= time_bucket($2::interval, $3::timestamp)
        AND bucket < time_bucket($2::interval, $4::timestamp)
        AND time_bucket($2::interval, bucket) + $2::interval
          <= (SELECT _timescaledb_functions.to_timestamp_without_timezone(until) FROM w)
      GROUP BY start, #{keys_sql}
    )
    SELECT w.until, b.*
    FROM w
    LEFT JOIN b ON true
    ORDER BY b.start, #{keys_sql}
    """
  end

  defp rollup(kind) when kind in [:numbers, :member_numbers] do
    %{lo: lo, hi: hi, first: first, last: last} = AggregateViews.rollup_keys()

    """
    #{lo} AS lo, #{hi} AS hi,
    #{first} AS first, #{last} AS last,
    sum(sum) AS sum, sum(count)::bigint AS count
    """
  end

  defp rollup(_states) do
    "min(first_at) AS first_at, max(last_at) AS last_at, sum(count)::bigint AS count"
  end

  defp watermark_of(view_sql) do
    """
    _timescaledb_functions.cagg_watermark(
      (SELECT mat_hypertable_id FROM _timescaledb_catalog.continuous_agg
       WHERE user_view_name = #{view_sql}))\
    """
  end
end
