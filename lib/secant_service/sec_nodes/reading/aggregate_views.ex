defmodule SecantService.SecNodes.Reading.AggregateViews do
  @moduledoc """
  The SQL of the continuous aggregates over `readings`, as custom statements
  for `SecantService.SecNodes.Reading`, in the order they are created.

  See the `Reading` moduledoc for what the views hold.
  """

  # Types whose readings are aggregated as numbers and as states.
  @number_types "('double','int','scaled')"
  @state_types "('enum','bool')"
  @element_types "('double','int','scaled','enum','bool')"

  # Arrays declared longer than this have only their length aggregated. It is in
  # the SQL of the views: another limit needs a migration that builds them anew.
  @max_elements 100

  # Bounds preventing float8 underflow/overflow casts from JSON numbers.
  @float8_min "2.4703282292062328e-324"
  @float8_max "179769313486231570814527423731704356798070567525844996598917476803157260780028538760589558632766878171540458953514382464234321326889464182768467546703537516986049910576551282076245490090389328944075868508455133942304583236903222948165808559332123348274797826204144723168738177180919299881250404026184124858368"

  # Epoch microseconds in float8 (`extract` uses numeric at twice the cost).
  @t ~S|round(date_part('epoch', r."timestamp") * 1e6)|

  # Buckets per policy refresh batch: 6 hours for 1m views, 1 day for 1h views.
  @minute_batch 360
  @hour_batch 24

  @doc """
  The longest array, by the `maxlen` its datainfo declares, whose elements are
  aggregated: a spectrum would add thousands of rows a minute that nothing
  reads, as the plots draw the elements of short arrays only.
  """
  def max_elements, do: @max_elements

  # Each kind of view: its 1-minute and its 1-hour view, and the keys that
  # identify a row within a bucket.
  @kinds [
    numbers: {:reading_numbers_1m, :reading_numbers_1h, ["idx"]},
    states: {:reading_states_1m, :reading_states_1h, ["idx", "state"]},
    member_numbers: {:reading_member_numbers_1m, :reading_member_numbers_1h, ["member", "idx"]},
    member_states:
      {:reading_member_states_1m, :reading_member_states_1h, ["member", "idx", "state"]}
  ]

  @doc "The name of the view of `kind` at `tier` (`:minute` or `:hour`)."
  def view(kind, :minute), do: @kinds |> Keyword.fetch!(kind) |> elem(0)
  def view(kind, :hour), do: @kinds |> Keyword.fetch!(kind) |> elem(1)

  @doc "The columns that identify a row of `kind` within a bucket."
  def row_keys(kind), do: @kinds |> Keyword.fetch!(kind) |> elem(2)

  @doc """
  How rows of number buckets join into one of a wider bucket: the SQL of the
  `[value, time]` keys that choose `lo` and `hi`, and of the `[time, value]`
  keys of `first` and `last`. The time of `hi` is negated, so that the earliest
  of equal ones wins. The buckets don't overlap, so two of them never have the
  same time, and the keys order them as `number_aggregates/2` does.
  """
  def rollup_keys do
    %{
      lo: "min(ARRAY[lo, lo_us::float8])",
      hi: "max(ARRAY[hi, -hi_us::float8])",
      first: "min(ARRAY[first_us::float8, first])",
      last: "max(ARRAY[last_us::float8, last])"
    }
  end

  @doc """
  The custom statements, as `%{name:, up:, down:}` (with `code?: true` for
  the views): the member function, then each 1-minute view, then each 1-hour
  view. A view's statement runs several `execute/1` calls, because a
  migration's `execute/1` runs one SQL command at a time. Its `down` drops
  the view, which drops its index, columnstore and policies with it.
  """
  def statements do
    # the 1-minute views first, so a migration's down drops the 1-hour views
    # before their sources
    [
      %{
        name: :reading_member_values,
        up: member_values_function(),
        down: "DROP FUNCTION reading_member_values(jsonb, jsonb)"
      }
    ] ++
      Enum.map(Keyword.keys(@kinds), &minute_view/1) ++
      Enum.map(Keyword.keys(@kinds), &hour_view/1)
  end

  @doc "The names of the views, 1-minute views first."
  def views do
    for tier <- [:minute, :hour], {kind, _} <- @kinds, do: Atom.to_string(view(kind, tier))
  end

  # The chunk intervals are set on every view: by default a view's is ten
  # times that of `readings`, and a view on a view inherits it. Uncompressed,
  # the 1-minute views grow about as fast as the readings, so theirs are a day
  # long and compressed soon after.
  defp minute_view(kind) do
    name = view(kind, :minute)
    # the state is no key of the compressed rows' order
    keys = Enum.join(row_keys(kind) -- ["state"], ", ")

    create_view(
      name,
      minute_select(kind),
      [chunk_interval(name, "1 day")] ++
        columnstore(name, keys, "6 hours", "1 hour") ++
        [policy(name, "1 minute", "1 minute", @minute_batch)]
    )
  end

  defp minute_select(:numbers), do: numbers_1m()
  defp minute_select(:states), do: states_1m()
  defp minute_select(:member_numbers), do: member_numbers_1m()
  defp minute_select(:member_states), do: member_states_1m()

  # Of the 1-hour views only the numbers are worth compressing: the others
  # have so few rows per parameter and chunk that it makes them larger.
  defp hour_view(kind) do
    name = view(kind, :hour)

    columnstore =
      if kind == :numbers, do: columnstore(name, "idx", "1 day", "6 hours"), else: []

    create_view(
      name,
      hour_select(kind),
      [chunk_interval(name, "10 days")] ++
        columnstore ++ [policy(name, "1 hour", "15 minutes", @hour_batch)]
    )
  end

  defp chunk_interval(name, interval),
    do: "SELECT set_chunk_time_interval('#{name}', INTERVAL '#{interval}')"

  defp columnstore(name, keys, compress_after, schedule) do
    [
      """
      ALTER MATERIALIZED VIEW #{name} SET (
        timescaledb.enable_columnstore = true,
        timescaledb.segmentby = 'parameter_id',
        timescaledb.orderby = 'bucket, #{keys}'
      )
      """,
      """
      CALL add_columnstore_policy(
        '#{name}',
        after => INTERVAL '#{compress_after}',
        schedule_interval => INTERVAL '#{schedule}'
      )
      """
    ]
  end

  defp policy(view, end_offset, schedule, batch) do
    """
    SELECT add_continuous_aggregate_policy('#{view}',
      start_offset => NULL,
      end_offset => INTERVAL '#{end_offset}',
      schedule_interval => INTERVAL '#{schedule}',
      buckets_per_batch => #{batch},
      refresh_newest_first => false
    )
    """
  end

  # 1-hour rollups: cast count back to bigint and group by the bucket
  # expression.
  defp hour_select(kind) when kind in [:numbers, :member_numbers] do
    keys = Enum.join(row_keys(kind), ", ")
    %{lo: lo, hi: hi, first: first, last: last} = rollup_keys()

    """
    SELECT
      parameter_id,
      time_bucket(INTERVAL '1 hour', bucket) AS bucket,
      #{keys},
      #{plain_columns(lo, hi, first, last, 2)},
      sum(sum) AS sum,
      sum(count)::bigint AS count
    FROM #{view(kind, :minute)}
    GROUP BY parameter_id, time_bucket(INTERVAL '1 hour', bucket), #{keys}
    """
  end

  defp hour_select(kind) do
    keys = Enum.join(row_keys(kind), ", ")

    """
    SELECT
      parameter_id,
      time_bucket(INTERVAL '1 hour', bucket) AS bucket,
      #{keys},
      min(first_at) AS first_at,
      max(last_at) AS last_at,
      sum(count)::bigint AS count
    FROM #{view(kind, :minute)}
    GROUP BY parameter_id, time_bucket(INTERVAL '1 hour', bucket), #{keys}
    """
  end

  # A view's statement: the view, created empty, its index on
  # (parameter_id, bucket), then `more` (chunks, columnstore and policies). The group
  # indexes TimescaleDB would add are off: the only one it would add besides
  # that, on (idx, bucket), no query uses.
  defp create_view(name, select, more) do
    sql = [
      """
      CREATE MATERIALIZED VIEW #{name}
      WITH (
        timescaledb.continuous,
        timescaledb.materialized_only = true,
        timescaledb.create_group_indexes = false
      ) AS
      #{select}
      WITH NO DATA
      """,
      "CREATE INDEX #{name}_parameter_id_bucket_index ON #{name} (parameter_id, bucket)"
      | more
    ]

    %{
      name: name,
      code?: true,
      up: Enum.map_join(sql, "\n", &execute/1),
      down: execute("DROP MATERIALIZED VIEW #{name}")
    }
  end

  # migration code that runs one SQL command
  defp execute(sql), do: ~s|execute(~S"""\n#{String.trim(sql)}\n""")\n|

  # Unpacks direct struct/tuple members (idx 1 for scalars, 0 for array length,
  # 1.. for array elements). Single non-STRICT SELECT so Postgres can inline it;
  # JSON type checks stay inside CASE since WHERE order is unspecified.
  defp member_values_function do
    array_ok = """
    CASE WHEN m.di ->> 'type' = 'array'
          AND m.di -> 'members' ->> 'type' IN #{@element_types}
          AND jsonb_typeof(m.val) = 'array'
        THEN NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(m.val) AS x(e)
          WHERE NOT #{fits("m.di -> 'members' ->> 'type'", "x.e")}
        )
        ELSE false
      END\
    """

    """
    CREATE FUNCTION reading_member_values(reading jsonb, datainfo jsonb)
    RETURNS TABLE(member text, idx int, type text, v jsonb)
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $fn$
      SELECT m.member, e.idx, e.type, e.v
      FROM (
        SELECT s.key AS member, s.value AS val, datainfo -> 'members' -> s.key AS di
        FROM jsonb_each(
          CASE WHEN datainfo ->> 'type' = 'struct' AND jsonb_typeof(reading) = 'object'
            THEN reading ELSE '{}'::jsonb END
        ) AS s
        UNION ALL
        SELECT (t.ord - 1)::text, t.val, datainfo -> 'members' -> (t.ord - 1)::int
        FROM jsonb_array_elements(
          CASE WHEN datainfo ->> 'type' = 'tuple' AND jsonb_typeof(reading) = 'array'
            THEN reading ELSE '[]'::jsonb END
        ) WITH ORDINALITY AS t(val, ord)
      ) AS m
      CROSS JOIN LATERAL (SELECT #{array_ok} AS array_ok OFFSET 0) AS k
      CROSS JOIN LATERAL (
        SELECT 1 AS idx, m.di ->> 'type' AS type, m.val AS v
        WHERE m.di ->> 'type' IN #{@element_types}
        UNION ALL
        SELECT 0, 'length',
          to_jsonb(CASE WHEN jsonb_typeof(m.val) = 'array' THEN jsonb_array_length(m.val) END)
        WHERE k.array_ok
        UNION ALL
        SELECT a.ord::int, m.di -> 'members' ->> 'type', a.val
        FROM jsonb_array_elements(
          CASE WHEN k.array_ok AND #{elements?("m.di")} THEN m.val ELSE '[]'::jsonb END
        ) WITH ORDINALITY AS a(val, ord)
      ) AS e
    $fn$
    """
  end

  # Whether JSON value `v` fits declared `type` (whole-number floats count as int).
  defp fits(type, v) do
    """
    CASE
        WHEN jsonb_typeof(#{v}) = 'number' THEN
          CASE
            WHEN #{type} = 'double' THEN
              abs(#{v}::numeric) = 0
                OR (abs(#{v}::numeric) > #{@float8_min}
                  AND abs(#{v}::numeric) <= #{@float8_max})
            WHEN #{type} IN ('int','scaled','enum') THEN
              CASE WHEN #{v}::numeric = trunc(#{v}::numeric)
                THEN #{v}::numeric >= -9223372036854775808 AND #{v}::numeric < 9223372036854775808
                ELSE false
              END
            ELSE false
          END
        WHEN jsonb_typeof(#{v}) = 'boolean' THEN #{type} = 'bool'
        ELSE false
      END\
    """
  end

  # Whether the elements of an array with datainfo `di` are aggregated. The
  # node wrote the datainfo, so `maxlen` may be anything or missing, and an
  # error here would stop the refresh for every parameter. AND may evaluate
  # its sides in any order, hence the CASE.
  defp elements?(di) do
    """
    CASE WHEN jsonb_typeof(#{di} -> 'maxlen') = 'number'
          THEN (#{di} ->> 'maxlen')::numeric BETWEEN 0 AND #{@max_elements}
          ELSE false
        END\
    """
  end

  # Scalar numbers (idx 1), array lengths (idx 0) and numeric elements (idx 1..).
  defp numbers_1m do
    """
    SELECT
      r.parameter_id,
      time_bucket(INTERVAL '1 minute', r."timestamp") AS bucket,
      (u.ord - CASE WHEN p.datainfo ->> 'type' = 'array' THEN 1 ELSE 0 END)::int AS idx,
      #{number_aggregates("u.v", "r.id")}
    FROM readings r
    JOIN parameters p ON p.id = r.parameter_id
    CROSS JOIN LATERAL unnest(
      CASE
        WHEN p.datainfo ->> 'type' IN #{@number_types}
          THEN ARRAY[coalesce(r.value_float, r.value_int::float8)]
        WHEN p.datainfo -> 'members' ->> 'type' IN #{@number_types} AND #{elements?("p.datainfo")}
          THEN ARRAY[coalesce(cardinality(r.value_float_array), cardinality(r.value_int_array))::float8]
            || coalesce(r.value_float_array, r.value_int_array::float8[])
        ELSE ARRAY[coalesce(
          cardinality(r.value_float_array),
          cardinality(r.value_int_array),
          cardinality(r.value_bool_array)
        )::float8]
      END
    ) WITH ORDINALITY AS u(v, ord)
    WHERE (
        p.datainfo ->> 'type' IN #{@number_types}
        OR (p.datainfo ->> 'type' = 'array' AND p.datainfo -> 'members' ->> 'type' IN #{@element_types})
      )
      AND abs(u.v) < 1e290
    GROUP BY r.parameter_id, bucket, idx
    """
  end

  # States of enum and bool parameters and arrays of them: one row per state
  # that occurs. Enums come from the int columns and bools from the bool
  # columns, unnested side by side; a bool becomes 0 or 1, and a NULL (a
  # reading kept as JSON) stays NULL and is dropped.
  defp states_1m do
    state = "coalesce(u.i, CASE WHEN u.b THEN 1 WHEN NOT u.b THEN 0 END)"

    """
    SELECT
      r.parameter_id,
      time_bucket(INTERVAL '1 minute', r."timestamp") AS bucket,
      u.ord::int AS idx,
      #{state} AS state,
      #{state_aggregates()}
    FROM readings r
    JOIN parameters p ON p.id = r.parameter_id
    CROSS JOIN LATERAL unnest(
      CASE
        WHEN p.datainfo ->> 'type' = 'enum' THEN ARRAY[r.value_int]
        WHEN p.datainfo ->> 'type' = 'array' AND p.datainfo -> 'members' ->> 'type' = 'enum'
          AND #{elements?("p.datainfo")}
          THEN r.value_int_array
      END,
      CASE
        WHEN p.datainfo ->> 'type' = 'bool' THEN ARRAY[r.value_bool]
        WHEN p.datainfo ->> 'type' = 'array' AND p.datainfo -> 'members' ->> 'type' = 'bool'
          AND #{elements?("p.datainfo")}
          THEN r.value_bool_array
      END
    ) WITH ORDINALITY AS u(i, b, ord)
    WHERE (
        p.datainfo ->> 'type' IN #{@state_types}
        OR (p.datainfo ->> 'type' = 'array' AND p.datainfo -> 'members' ->> 'type' IN #{@state_types})
      )
      AND #{state} IS NOT NULL
    GROUP BY r.parameter_id, bucket, idx, state
    """
  end

  # Number members of structs and tuples, and the length (idx 0) of their
  # array members.
  defp member_numbers_1m do
    """
    SELECT
      r.parameter_id,
      time_bucket(INTERVAL '1 minute', r."timestamp") AS bucket,
      m.member,
      m.idx,
      #{number_aggregates(member_number(), "r.id")}
    FROM readings r
    JOIN parameters p ON p.id = r.parameter_id
    CROSS JOIN LATERAL reading_member_values(r.value_json -> 'value', p.datainfo) AS m
    WHERE p.datainfo ->> 'type' IN ('struct','tuple')
      AND NOT r.value_json ? 'type'
      AND m.type IN ('double','int','scaled','length')
      AND #{member_number()} IS NOT NULL
    GROUP BY r.parameter_id, bucket, m.member, m.idx
    """
  end

  # Enum and bool members of structs and tuples.
  defp member_states_1m do
    """
    SELECT
      r.parameter_id,
      time_bucket(INTERVAL '1 minute', r."timestamp") AS bucket,
      m.member,
      m.idx,
      #{member_state()} AS state,
      #{state_aggregates()}
    FROM readings r
    JOIN parameters p ON p.id = r.parameter_id
    CROSS JOIN LATERAL reading_member_values(r.value_json -> 'value', p.datainfo) AS m
    WHERE p.datainfo ->> 'type' IN ('struct','tuple')
      AND NOT r.value_json ? 'type'
      AND m.type IN #{@state_types}
      AND #{member_state()} IS NOT NULL
    GROUP BY r.parameter_id, bucket, m.member, m.idx, state
    """
  end

  # Guarded JSON-to-float8 cast (nested CASE enforces check order before casting).
  defp member_number do
    """
    CASE WHEN jsonb_typeof(m.v) = 'number' THEN
        CASE WHEN abs(m.v::numeric) < 1e290
            AND (m.v::numeric = 0 OR abs(m.v::numeric) > #{@float8_min})
            AND (m.type NOT IN ('int','scaled')
              OR (m.v::numeric = trunc(m.v::numeric)
                AND m.v::numeric >= -9223372036854775808
                AND m.v::numeric < 9223372036854775808))
          THEN m.v::numeric::float8 END
      END\
    """
  end

  # A member's state, or NULL: an enum must be a whole number within bigint,
  # a bool a JSON boolean.
  defp member_state do
    """
    CASE
        WHEN m.type = 'enum' AND jsonb_typeof(m.v) = 'number' THEN
          CASE WHEN m.v::numeric = trunc(m.v::numeric)
              AND m.v::numeric >= -9223372036854775808
              AND m.v::numeric < 9223372036854775808
            THEN m.v::numeric::bigint END
        WHEN m.type = 'bool' AND jsonb_typeof(m.v) = 'boolean' THEN
          CASE WHEN m.v = 'true'::jsonb THEN 1::bigint ELSE 0::bigint END
      END\
    """
  end

  defp state_aggregates do
    """
    min(r."timestamp") AS first_at,
      max(r."timestamp") AS last_at,
      count(*) AS count
    """
  end

  # Extremes are chosen as [value, time, id] and first/last as
  # [time, id, value], so ties go to the earliest timestamp, then the lowest id.
  defp number_aggregates(v, id) do
    lo = "min(ARRAY[#{v}, #{@t}, #{id}::float8])"
    hi = "max(ARRAY[#{v}, -#{@t}, -#{id}::float8])"
    first = "min(ARRAY[#{@t}, #{id}::float8, #{v}])"
    last = "max(ARRAY[#{@t}, #{id}::float8, #{v}])"

    """
    #{plain_columns(lo, hi, first, last, 3)},
      sum(#{v}) AS sum,
      count(*) AS count
    """
  end

  # Value and time (epoch microseconds) of the chosen keys as columns of their
  # own: an array of them takes 48 bytes a key and compresses badly. The time
  # of `hi` is negated in its key, and the value of `first` and `last` is their
  # key's element `n`.
  defp plain_columns(lo, hi, first, last, n) do
    String.trim("""
    (#{lo})[1] AS lo,
      (#{lo})[2]::bigint AS lo_us,
      (#{hi})[1] AS hi,
      (-(#{hi})[2])::bigint AS hi_us,
      (#{first})[#{n}] AS first,
      (#{first})[1]::bigint AS first_us,
      (#{last})[#{n}] AS last,
      (#{last})[1]::bigint AS last_us
    """)
  end
end
