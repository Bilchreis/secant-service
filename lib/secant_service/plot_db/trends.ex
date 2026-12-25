defmodule SecantService.PlotDB.Trends do
  @moduledoc """
  The readings of many number parameters over one stretch of time, thinned
  for small trend lines (the sparklines of a historical system view), in one
  query.

  Each time bucket keeps the readings with its lowest and highest value, so a
  short spike survives. A bucket with one or two readings keeps them as they
  are.
  """

  alias Ecto.Adapters.SQL
  alias SecantService.Repo

  @doc """
  `%{parameter_id => [[t, value]]}`, oldest first, of the readings between
  `from` and `to` (Unix ms, both included), at most two per `bucket_ms`.

  A parameter in `held` starts with the reading in force at `from`, at that
  time: a setpoint or a setting is only recorded when it changes.
  """
  def load(ids, held, from, to, bucket_ms)

  def load([], _held, _from, _to, _bucket_ms), do: %{}

  # Only placeholders, no interpolation.
  # sobelow_skip ["SQL.Query"]
  def load(ids, held, from, to, bucket_ms) do
    sql = """
    SELECT p.id, b.* FROM unnest($1::bigint[]) AS p(id) CROSS JOIN LATERAL (
      SELECT first(r.timestamp, v.v), min(v.v), last(r.timestamp, v.v), max(v.v)
      FROM readings r, LATERAL (SELECT coalesce(r.value_float, r.value_int::float8) AS v) v
      WHERE r.parameter_id = p.id AND r.timestamp >= $3 AND r.timestamp <= $4
        AND v.v IS NOT NULL
      GROUP BY time_bucket($5::interval, r.timestamp)
    ) b
    UNION ALL
    SELECT p.id, h.t, h.v, h.t, h.v FROM unnest($2::bigint[]) AS p(id) CROSS JOIN LATERAL (
      SELECT $3::timestamp AS t, coalesce(r.value_float, r.value_int::float8) AS v
      FROM readings r
      WHERE r.parameter_id = p.id AND r.timestamp < $3
      ORDER BY r.timestamp DESC LIMIT 1
    ) h
    """

    interval = %Postgrex.Interval{microsecs: bucket_ms * 1000}

    Repo
    |> SQL.query!(sql, [ids, held, naive(from, 0), naive(to, 999), interval])
    |> Map.fetch!(:rows)
    |> Enum.group_by(&hd/1, &tl/1)
    |> Map.new(fn {id, rows} -> {id, points(rows)} end)
  end

  defp points(rows) do
    rows
    |> Enum.flat_map(fn [t_low, low, t_high, high] -> [{ms(t_low), low}, {ms(t_high), high}] end)
    # NaN and infinities come as atoms
    |> Enum.filter(fn {_t, value} -> is_number(value) end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.dedup()
    |> Enum.map(fn {t, value} -> [t, value] end)
  end

  defp naive(ms, us),
    do:
      ms
      |> DateTime.from_unix!(:millisecond)
      |> DateTime.add(us, :microsecond)
      |> DateTime.to_naive()

  defp ms(naive), do: naive |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(:millisecond)
end
