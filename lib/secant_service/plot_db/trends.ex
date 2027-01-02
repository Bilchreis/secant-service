defmodule SecantService.PlotDB.Trends do
  @moduledoc """
  The readings of many number parameters over one stretch of time, thinned
  for small trend lines (the sparklines of the cards and system views), in
  one query.

  Each time bucket keeps the readings with its lowest and highest value, so a
  short spike survives, and its last one, which the line goes on from.
  """

  alias Ecto.Adapters.SQL
  alias SecantService.Repo

  @doc """
  `%{parameter_id => [[t, value]]}`, oldest first, of the readings between
  `from` and `to` (Unix ms, both included), at most three per
  `bucket_ms`.

  A parameter in `held` starts with the reading in force at `from`, at that
  time: a setpoint or a setting is only recorded when it changes.
  """
  def load(ids, held, from, to, bucket_ms)

  def load([], _held, _from, _to, _bucket_ms), do: %{}

  # Only placeholders, no interpolation.
  # sobelow_skip ["SQL.Query"]
  def load(ids, held, from, to, bucket_ms) do
    sql = """
    SELECT p.id, 1 AS rank,
           (EXTRACT(EPOCH FROM b.t_low) * 1000000)::bigint, b.low,
           (EXTRACT(EPOCH FROM b.t_high) * 1000000)::bigint, b.high,
           (EXTRACT(EPOCH FROM b.t_last) * 1000000)::bigint, b.last
    FROM unnest($1::bigint[]) AS p(id) CROSS JOIN LATERAL (
      SELECT first(r.timestamp, v.v) AS t_low, min(v.v) AS low,
             last(r.timestamp, v.v) AS t_high, max(v.v) AS high,
             max(r.timestamp) AS t_last, last(v.v, r.timestamp) AS last
      FROM readings r, LATERAL (SELECT coalesce(r.value_float, r.value_int::float8) AS v) v
      WHERE r.parameter_id = p.id AND r.timestamp >= $3 AND r.timestamp <= $4
        AND v.v IS NOT NULL
      GROUP BY time_bucket($5::interval, r.timestamp)
    ) b
    UNION ALL
    SELECT p.id, 2, l.t_us, l.v, l.t_us, l.v, l.t_us, l.v
    FROM unnest($2::bigint[]) AS p(id) CROSS JOIN LATERAL (
      SELECT DISTINCT ON (time_bucket($5::interval, r.timestamp))
             (EXTRACT(EPOCH FROM r.timestamp) * 1000000)::bigint AS t_us, v.v
      FROM readings r, LATERAL (SELECT coalesce(r.value_float, r.value_int::float8) AS v) v
      WHERE r.parameter_id = p.id AND r.timestamp >= $3 AND r.timestamp <= $4
        AND v.v IS NOT NULL
      ORDER BY time_bucket($5::interval, r.timestamp), r.timestamp DESC, r.id DESC
    ) l
    UNION ALL
    SELECT p.id, 0, h.t_us, h.v, h.t_us, h.v, h.t_us, h.v
    FROM unnest($2::bigint[]) AS p(id) CROSS JOIN LATERAL (
      SELECT (EXTRACT(EPOCH FROM $3::timestamp) * 1000000)::bigint AS t_us,
             coalesce(r.value_float, r.value_int::float8) AS v
      FROM readings r
      WHERE r.parameter_id = p.id AND r.timestamp < $3
      ORDER BY r.timestamp DESC, r.id DESC LIMIT 1
    ) h
    """

    interval = %Postgrex.Interval{microsecs: bucket_ms * 1000}

    Repo
    |> SQL.query!(sql, [ids, held, naive(from, 0), naive(to, 999), interval])
    |> Map.fetch!(:rows)
    |> Enum.group_by(&hd/1, &tl/1)
    |> Map.new(fn {id, rows} -> {id, points(rows)} end)
  end

  # In the order of the stored times, which are finer than the milliseconds
  # drawn. Of equal ones, the reading in force at the start comes first and the
  # last of its bucket last (`rank`); the second branch settles which of several
  # at one time a held parameter has, the last one stored.
  defp points(rows) do
    rows
    |> Enum.flat_map(fn [rank, t_low, low, t_high, high, t_last, last] ->
      [{t_low, {rank, 0}, low}, {t_high, {rank, 0}, high}, {t_last, {rank, 1}, last}]
    end)
    # NaN and infinities come as atoms
    |> Enum.filter(fn {_us, _rank, value} -> is_number(value) end)
    |> Enum.sort_by(fn {us, rank, _value} -> {us, rank} end)
    |> Enum.map(fn {us, _rank, value} -> [div(us, 1000), value] end)
    |> Enum.dedup()
  end

  defp naive(ms, us),
    do:
      ms
      |> DateTime.from_unix!(:millisecond)
      |> DateTime.add(us, :microsecond)
      |> DateTime.to_naive()
end
