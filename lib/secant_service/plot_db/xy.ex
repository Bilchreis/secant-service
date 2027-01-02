defmodule SecantService.PlotDB.XY do
  @moduledoc """
  Stored readings of several quantities aligned in time, for plots of one
  quantity against another (the `sv_xy_plot` widget of system views).

  `aligned/2` returns rows `[t, v1, …, vn]` (t in Unix microseconds) for a
  list of quantities (`SecantService.PlotDB.XY.Quantity`), the first of
  them the lead, paired in one of two ways:

    * `:exact`: a reading of each other quantity with the lead reading's
      timestamp, as a node stamps quantities it measured together, or as
      two members of one stored value always are;
    * `{:asof, ms}`: for each lead reading, each other quantity's latest
      reading at or before it, no more than `ms` older.

  A lead reading without a partner is left out. The database thins the
  rows to at most `max` (keeping every n-th, the first and the last), so a
  load costs what is drawn, not what is stored.

  `segment_start/2`, `segment_end/3`, `changes/3` and `latest/2` read a state
  quantity's runs of equal values: where the latest one began and ends, and
  where it changed in a span.

  Queries are SQL with positional parameters; only column names come from
  code, never from the node or the view.
  """

  alias Ecto.Adapters.SQL
  alias SecantService.PlotDB.XY.Quantity
  alias SecantService.Repo

  @default_max 20_000
  # how far back the start of a run is looked for first (µs): two chunks
  @recent_us 2 * 86_400_000_000
  # a load of a long run may take seconds (the pool's default is 15 s)
  @timeout 60_000

  @doc "The rows an x–y plot is given at most, unless it asks for another number."
  def default_max, do: @default_max

  @doc """
  Rows `[t_us, v1, …, vn]` of `quantities`, in time order, for the span
  `(from, to]` (Unix microseconds).

  Options: `from:`, `to:` (required), `pair:` (`:exact`, the default, or
  `{:asof, ms}`), `max:` (rows, #{@default_max} unless given) and
  `positive:` (the indices into `quantities` whose values must be above
  zero, for log axes).
  """
  # The SQL interpolates only fixed fragments: table aliases, a column atom
  # from Storage.column/1 and $n placeholders; every value is a parameter.
  # sobelow_skip ["SQL.Query"]
  def aligned([%Quantity{} | _] = quantities, opts) do
    {sql, params} = aligned_query(quantities, opts)

    # A run's parameters are new to the planner's statistics until the table
    # is analysed again; it then takes them for a row or two and joins in a
    # nested loop, which is quadratic (5 s for 8 000 pairs). Both pairings
    # are linear as merge joins and ordered scans, whatever the statistics.
    # the deadline of the transaction's connection is the one that counts
    {:ok, rows} =
      Repo.transaction(
        fn ->
          SQL.query!(Repo, "SET LOCAL enable_nestloop = off", [])
          SQL.query!(Repo, sql, params, timeout: @timeout).rows
        end,
        timeout: @timeout
      )

    rows
  end

  @doc false
  # the statement of `aligned/2` and its parameters, for EXPLAIN in the bench
  def aligned_query(quantities, opts) do
    from = Keyword.fetch!(opts, :from)
    to = Keyword.fetch!(opts, :to)
    # the stride needs room for the first and the last row
    max = opts |> Keyword.get(:max, @default_max) |> max(2)
    positive = MapSet.new(Keyword.get(opts, :positive, []))

    {sql, params} =
      case {Keyword.get(opts, :pair, :exact), one_parameter?(quantities)} do
        {:exact, _} -> exact_sql(quantities, positive)
        # members of one reading: as-of is the same as exact
        {{:asof, _ms}, true} -> exact_sql(quantities, positive)
        {{:asof, ms}, false} when is_integer(ms) and ms >= 0 -> asof_sql(quantities, positive, ms)
      end

    {sql, params ++ [naive(from), naive(to), max]}
  end

  defp one_parameter?([lead | rest]), do: Enum.all?(rest, &(&1.parameter_id == lead.parameter_id))

  # Joins lead readings on equal timestamps with each other parameter and applies stride.
  defp exact_sql([lead | _] = quantities, positive) do
    aliases = aliases(quantities)

    {joins, params} =
      quantities
      |> Enum.map(& &1.parameter_id)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == lead.parameter_id))
      |> Enum.map_reduce([lead.parameter_id], fn id, params ->
        a = Map.fetch!(aliases, id)
        n = length(params) + 1

        {"JOIN readings #{a} ON #{a}.parameter_id = $#{n} AND #{a}.timestamp = l.timestamp",
         params ++ [id]}
      end)

    {exprs, params} = number_exprs(quantities, aliases, params)
    conditions = conditions(exprs, positive)
    n = length(params)

    sql = """
    WITH p AS (
      SELECT l.timestamp AS ts, #{select_list(exprs)},
             row_number() OVER (ORDER BY l.timestamp) AS n, count(*) OVER () AS total
      FROM readings l
      #{Enum.join(joins, "\n  ")}
      WHERE l.parameter_id = $1 AND l.timestamp > $#{n + 1} AND l.timestamp <= $#{n + 2}
        AND #{conditions}
    )
    SELECT #{epoch_us("ts")}, #{value_list(length(exprs))} FROM p
    WHERE #{stride(n + 3)}
    ORDER BY ts
    """

    {sql, params}
  end

  # Thins the lead first, then merges time-ordered scans with running max `[t, value]`
  # arrays to avoid per-row chunk decompression on compressed chunks.
  defp asof_sql([lead | _] = quantities, positive, ms) do
    indexed = Enum.with_index(quantities)
    {own, others} = Enum.split_with(indexed, fn {q, _} -> q.parameter_id == lead.parameter_id end)

    {own_exprs, params} =
      Enum.map_reduce(own, [lead.parameter_id], fn {q, i}, params ->
        {sql, params} = number_expr(q, "l", params)
        {{i, sql}, params}
      end)

    tolerance = length(params) + 1
    # in seconds: the running arrays hold epoch seconds (float8, exact to
    # the microsecond), which compare far faster than numeric
    params = params ++ [ms / 1000]

    # the lead's branch: its values, no arrays
    lead_columns =
      Enum.map(own_exprs, fn {i, sql} -> "#{sql} AS v#{i}" end) ++
        Enum.map(others, fn {_, i} -> "NULL::float8[] AS a#{i}" end)

    {other_branches, params} =
      Enum.map_reduce(others, params, fn {q, i}, params ->
        params = params ++ [q.parameter_id]
        id = length(params)
        {sql, params} = number_expr(q, "r", params)

        columns =
          Enum.map(own_exprs, fn _ -> "NULL::float8" end) ++
            Enum.map(others, fn {_, j} -> asof_column(j == i, sql) end)

        branch = fn n ->
          """
          (SELECT r.timestamp AS ts, #{Enum.join(columns, ", ")} FROM readings r
           WHERE r.parameter_id = $#{id}
             AND r.timestamp > $#{n + 1}::timestamp - $#{tolerance}::float8 * interval '1 second'
             AND r.timestamp <= $#{n + 2} AND #{sql} IS NOT NULL
           ORDER BY r.timestamp)
          """
        end

        {branch, params}
      end)

    n = length(params)

    lead_range =
      "l.parameter_id = $1 AND l.timestamp > $#{n + 1} AND l.timestamp <= $#{n + 2} AND " <>
        conditions(own_exprs, positive)

    branches =
      [
        """
        (SELECT ts, #{Enum.map_join(lead_columns, ", ", &column_name/1)} FROM (
           SELECT l.timestamp AS ts, #{Enum.join(lead_columns, ", ")},
                  row_number() OVER (ORDER BY l.timestamp) AS n,
                  (SELECT count(*) FROM readings l WHERE #{lead_range}) AS total
           FROM readings l
           WHERE #{lead_range}
         ) s
         WHERE #{stride(n + 3)}
         ORDER BY ts)
        """
        | Enum.map(other_branches, & &1.(n))
      ]

    lead_value = elem(hd(own_exprs), 0)

    running =
      Enum.map_join(others, ", ", fn {_, i} -> "max(a#{i}) OVER (ORDER BY ts) AS m#{i}" end)

    partner_conditions =
      Enum.map_join(others, " AND ", fn {_, i} ->
        recent = "m#{i}[1] >= date_part('epoch', ts) - $#{tolerance}::float8"
        if MapSet.member?(positive, i), do: "#{recent} AND m#{i}[2] > 0", else: recent
      end)

    values =
      Enum.map_join(indexed, ", ", fn {_, i} ->
        if Enum.any?(own, &(elem(&1, 1) == i)), do: "v#{i}", else: "m#{i}[2] AS v#{i}"
      end)

    sql = """
    WITH u AS (
      #{Enum.join(branches, "UNION ALL\n")}
    ), w AS (
      SELECT ts, #{Enum.map_join(own_exprs, ", ", fn {i, _} -> "v#{i}" end)}, #{running} FROM u
    ), p AS (
      SELECT ts, #{values} FROM w
      WHERE v#{lead_value} IS NOT NULL AND #{partner_conditions}
    )
    SELECT #{epoch_us("ts")}, #{value_list(length(quantities))} FROM p
    ORDER BY ts
    """

    {sql, params}
  end

  # -- runs of a state -------------------------------------------------------

  @doc """
  The run of equal values of `quantity` that is in force at `to`, as
  `{start_us, value}`: it starts at the first reading after the last one
  with another value, or at the first reading of all when there is none.
  nil when nothing was read up to `to`. Repeated equal readings do not
  start a run, and empty values (`""`, null) are left out: a queue's
  current item that is empty while idle keeps the last item's run.
  """
  # Fixed fragments and placeholders only (see aligned/2).
  # sobelow_skip ["SQL.Query"]
  def segment_start(%Quantity{} = q, to) do
    # a statement without a lower bound is planned over every chunk, which
    # takes longer than running it; a run that began in the last days needs none
    {sql, params} = segment_start_query(q, to, to - @recent_us)

    case SQL.query!(Repo, sql, params).rows do
      # no start: two values share the time stamp of the newest reading
      [[start, value, true]] when is_integer(start) -> segment(q, start, value)
      _ -> segment_start_anywhere(q, to)
    end
  end

  # Fixed fragments and placeholders only (see aligned/2).
  # sobelow_skip ["SQL.Query"]
  defp segment_start_anywhere(q, to) do
    {sql, params} = segment_start_query(q, to)

    case SQL.query!(Repo, sql, params).rows do
      [[start, value, _whole?]] when is_integer(start) -> segment(q, start, value)
      _ -> nil
    end
  end

  defp segment(q, start, value), do: {start, Quantity.state(q, Jason.decode!(value))}

  @doc false
  # The statements of `segment_start/2` and their parameters, for EXPLAIN in the
  # bench. With `since` they read only what is after it; the last column says
  # whether the run before was found, so that the start is not cut off.
  def segment_start_query(q, to, since \\ nil) do
    {v, params} = state_expr(q, "r", [q.parameter_id])
    {v_cur, params} = state_expr(q, "c", params)
    n = length(params)
    after_since = &if(since, do: "AND #{&1}.timestamp > $#{n + 2}")

    # Scalar subqueries bound the scan so only the current run's compressed
    # batches (ordered newest-first) are decompressed.
    sql = """
    WITH cur AS MATERIALIZED (
      SELECT r.timestamp AS ts, #{v} AS v FROM readings r
      WHERE r.parameter_id = $1 AND r.timestamp <= $#{n + 1} AND #{present(v)}
        #{after_since.("r")}
      ORDER BY r.timestamp DESC LIMIT 1
    ), prev AS MATERIALIZED (
      SELECT (
        SELECT c.timestamp FROM readings c
        WHERE c.parameter_id = $1 AND c.timestamp <= cur.ts AND #{present(v_cur)}
          AND #{v_cur} IS DISTINCT FROM cur.v #{after_since.("c")}
        ORDER BY c.timestamp DESC LIMIT 1
      ) AS ts FROM cur
    )
    SELECT #{epoch_us("min(r.timestamp)")}, (SELECT v::text FROM cur),
           (SELECT ts FROM prev) IS NOT NULL
    FROM readings r
    WHERE r.parameter_id = $1 AND #{present(v)} #{after_since.("r")}
      AND r.timestamp <= (SELECT ts FROM cur)
      AND r.timestamp > (SELECT coalesce(ts, '-infinity'::timestamp) FROM prev)
    """

    {sql, params ++ [naive(to) | if(since, do: [naive(since)], else: [])]}
  end

  @doc """
  When the run of `value` that is in force at `to` ends (Unix microseconds):
  the first reading after `to` with another value, or nil when there is none.
  A `value` of nil stands for no reading yet. Empty values do not end a run, as
  they do not start one (`segment_start/2`).
  """
  # Fixed fragments and placeholders only (see aligned/2).
  # sobelow_skip ["SQL.Query"]
  def segment_end(%Quantity{} = q, value, to) do
    {v, params} = state_expr(q, "r", [q.parameter_id])
    n = length(params)

    sql = """
    SELECT #{epoch_us("r.timestamp")} FROM readings r
    WHERE r.parameter_id = $1 AND r.timestamp > $#{n + 1} AND #{present(v)}
      AND #{v} IS DISTINCT FROM $#{n + 2}::jsonb
    ORDER BY r.timestamp LIMIT 1
    """

    case SQL.query!(Repo, sql, params ++ [naive(to), value]).rows do
      [[changed]] -> changed
      [] -> nil
    end
  end

  @doc """
  The readings of `quantity` in `(from, to]` whose value differs from the
  reading before, as `[{t_us, value}]` in time order. The first reading of
  the span always counts.
  """
  # Fixed fragments and placeholders only (see aligned/2).
  # sobelow_skip ["SQL.Query"]
  def changes(%Quantity{} = q, from, to) do
    {v, params} = state_expr(q, "r", [q.parameter_id])
    n = length(params)

    sql = """
    SELECT #{epoch_us("ts")}, v FROM (
      SELECT r.timestamp AS ts, #{v} AS v,
             #{v} IS DISTINCT FROM lag(#{v}) OVER (ORDER BY r.timestamp, r.id) AS changed
      FROM readings r
      WHERE r.parameter_id = $1 AND r.timestamp > $#{n + 1} AND r.timestamp <= $#{n + 2}
        AND #{v} IS NOT NULL
    ) c
    WHERE changed
    ORDER BY ts
    """

    Repo
    |> SQL.query!(sql, params ++ [naive(from), naive(to)])
    |> Map.fetch!(:rows)
    |> Enum.map(fn [t, value] -> {t, Quantity.state(q, value)} end)
  end

  @doc """
  The latest reading of `quantity` at or before `to`, as `{t_us, value}`,
  or nil: a float for a number, the stored value for a state.
  """
  def latest(%Quantity{} = q, to) do
    case readings(q, nil, to, 1) do
      [reading] -> reading
      [] -> nil
    end
  end

  @doc """
  The readings of `quantity` from `from` to `to` (both included), the
  latest `limit` of them, oldest first, as in `latest/2`.
  """
  def recent(%Quantity{} = q, from, to, limit),
    do: q |> readings(from, to, limit) |> Enum.reverse()

  @doc """
  Whether `quantity` has more than `count` readings in `(from, to]`, so that
  `aligned/2` with it as the lead may thin to `count` rows. Stops counting there.
  """
  # A fixed statement; every value is a parameter.
  # sobelow_skip ["SQL.Query"]
  def more_than?(%Quantity{} = q, from, to, count) do
    sql = """
    SELECT count(*) FROM (
      SELECT 1 FROM readings r
      WHERE r.parameter_id = $1 AND r.timestamp > $2 AND r.timestamp <= $3
      LIMIT $4
    ) s
    """

    %{rows: [[n]]} =
      SQL.query!(Repo, sql, [q.parameter_id, naive(from), naive(to), count + 1])

    n > count
  end

  # newest first
  # Fixed fragments and placeholders only (see aligned/2).
  # sobelow_skip ["SQL.Query"]
  defp readings(q, from, to, limit) do
    {v, params} =
      case q.kind do
        :number -> number_expr(q, "r", [q.parameter_id])
        :state -> state_expr(q, "r", [q.parameter_id])
      end

    n = length(params)
    since = if from, do: "AND r.timestamp >= $#{n + 3}", else: ""

    sql = """
    SELECT #{epoch_us("r.timestamp")}, #{v} FROM readings r
    WHERE r.parameter_id = $1 AND r.timestamp <= $#{n + 1} #{since} AND #{v} IS NOT NULL
    ORDER BY r.timestamp DESC LIMIT $#{n + 2}
    """

    bounds = if from, do: [naive(to), limit, naive(from)], else: [naive(to), limit]

    Repo
    |> SQL.query!(sql, params ++ bounds)
    |> Map.fetch!(:rows)
    |> Enum.map(fn
      [t, value] when q.kind == :state -> {t, Quantity.state(q, value)}
      [t, value] -> {t, value}
    end)
  end

  @doc """
  Runs `fun` in a transaction that sees one snapshot of the database, so
  the statements of a load agree with each other while the node's writer
  stores; returns what `fun` returns.
  """
  def snapshot(fun), do: snapshot(fun, Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox)

  @doc false
  # in the tests' sandbox every connection is in a transaction of its own
  # already, whose level cannot be set, and that the page's processes share
  def snapshot(fun, true = _sandbox), do: fun.()

  def snapshot(fun, false) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          SQL.query!(Repo, "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ", [])
          fun.()
        end,
        timeout: @timeout
      )

    result
  end

  # -- SQL pieces ------------------------------------------------------------

  # an other quantity's column in its own branch of the as-of union: its
  # time and value; null in the other branches
  defp asof_column(true, sql), do: "ARRAY[date_part('epoch', r.timestamp), #{sql}]"
  defp asof_column(false, _sql), do: "NULL::float8[]"

  # a table alias per parameter: the lead's is `l`
  defp aliases([lead | _] = quantities) do
    quantities
    |> Enum.map(& &1.parameter_id)
    |> Enum.uniq()
    |> Enum.with_index()
    |> Map.new(fn {id, i} -> {id, if(id == lead.parameter_id, do: "l", else: "r#{i}")} end)
  end

  defp number_exprs(quantities, aliases, params) do
    quantities
    |> Enum.with_index()
    |> Enum.map_reduce(params, fn {q, i}, params ->
      {sql, params} = number_expr(q, Map.fetch!(aliases, q.parameter_id), params)
      {{i, sql}, params}
    end)
  end

  # every value present, and above zero where it must be
  defp conditions(exprs, positive) do
    Enum.map_join(exprs, " AND ", fn {i, sql} ->
      if MapSet.member?(positive, i), do: "#{sql} > 0", else: "#{sql} IS NOT NULL"
    end)
  end

  # "expr AS name" -> "name"
  defp column_name(column), do: column |> String.split(" AS ") |> List.last()

  defp select_list(exprs), do: Enum.map_join(exprs, ", ", fn {i, sql} -> "#{sql} AS v#{i}" end)
  defp value_list(count), do: Enum.map_join(0..(count - 1), ", ", &"v#{&1}")

  # every n-th row, the first and the last, at most $max of them
  # every k-th row from the first, and the last; with k = ceil((total - 1) /
  # (max - 1)) that is at most max rows (the last is on the stride whenever
  # the count would otherwise reach max)
  defp stride(max),
    do:
      "total <= $#{max} OR (n - 1) % ceil((total - 1)::float / ($#{max} - 1))::int = 0 OR n = total"

  # a segment value that counts: not null, and not empty
  defp present(v), do: "#{v} IS NOT NULL AND #{v} NOT IN ('\"\"'::jsonb, 'null'::jsonb)"

  defp epoch_us(sql), do: "(extract(epoch from #{sql}) * 1000000)::bigint"

  # a quantity's value as float8 (null where it has none)
  defp number_expr(%Quantity{} = q, a, params) do
    {sql, params} = raw_number(q, a, params)

    case q.scale do
      nil -> {sql, params}
      scale -> {"(#{sql} * $#{length(params) + 1}::float8)", params ++ [scale]}
    end
  end

  defp raw_number(%{column: :value_float, keys: []}, a, params), do: {"#{a}.value_float", params}

  defp raw_number(%{column: :value_int, keys: []}, a, params),
    do: {"#{a}.value_int::float8", params}

  defp raw_number(%{column: :value_float_array, keys: [index]}, a, params),
    do: {"#{a}.value_float_array[$#{length(params) + 1}::int]", params ++ [array_index(index)]}

  defp raw_number(%{column: :value_int_array, keys: [index]}, a, params),
    do:
      {"#{a}.value_int_array[$#{length(params) + 1}::int]::float8",
       params ++ [array_index(index)]}

  defp raw_number(%{column: :value_json, keys: keys}, a, params) do
    n = length(params) + 1
    {"json_float8(#{a}.value_json #> $#{n}::text[])", params ++ [["value" | keys]]}
  end

  @state_columns [
    :value_float,
    :value_int,
    :value_bool,
    :value_text,
    :value_float_array,
    :value_int_array,
    :value_bool_array,
    :value_text_array
  ]

  # a state quantity's value as jsonb, so that values of every type compare
  defp state_expr(%{column: :value_json, keys: keys}, a, params),
    do: {"(#{a}.value_json #> $#{length(params) + 1}::text[])", params ++ [["value" | keys]]}

  defp state_expr(%{column: column, keys: [index]}, a, params) when column in @state_columns,
    do: {"to_jsonb(#{a}.#{column}[$#{length(params) + 1}::int])", params ++ [array_index(index)]}

  defp state_expr(%{column: column, keys: []}, a, params) when column in @state_columns,
    do: {"to_jsonb(#{a}.#{column})", params}

  # SQL arrays count from 1
  defp array_index(index), do: String.to_integer(index) + 1

  defp naive(us), do: us |> DateTime.from_unix!(:microsecond) |> DateTime.to_naive()
end
