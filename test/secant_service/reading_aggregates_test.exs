defmodule SecantService.ReadingAggregatesTest do
  @moduledoc """
  The continuous aggregates over `readings`, checked against the scenarios
  of the `reading-aggregates` spec. They refresh views, so they run outside
  the sandbox (see `SecantService.AggregateHelpers`).
  """
  use ExUnit.Case, async: false

  import SecantService.AggregateHelpers

  alias SecantService.SecNodes.Reading.AggregateViews

  setup_all :setup_aggregates

  @minute ~U[2026-01-05 10:00:00.000000Z]

  # a time `s` seconds into the test's minute bucket
  defp at(s), do: DateTime.add(@minute, s * 1_000_000, :microsecond)
  defp us(%DateTime{} = t), do: DateTime.to_unix(t, :microsecond)

  @double %{"type" => "double"}
  @int %{"type" => "int"}
  @enum %{"type" => "enum", "members" => %{"off" => 0, "on" => 1, "error" => 2}}
  defp array(member, maxlen \\ 100),
    do: %{"type" => "array", "members" => member, "minlen" => 0, "maxlen" => maxlen}

  # The number rows of a parameter, keyed by idx.
  defp numbers(parameter) do
    for row <- rows("reading_numbers_1m", parameter), into: %{} do
      {row["idx"],
       %{
         min: row["lo"],
         min_at: row["lo_us"],
         max: row["hi"],
         max_at: row["hi_us"],
         sum: row["sum"],
         count: row["count"],
         first: row["first"],
         first_at: row["first_us"],
         last: row["last"],
         last_at: row["last_us"]
       }}
    end
  end

  describe "reading_numbers_1m" do
    test "scalars: min/max/mean/first/last, earliest tie-breaking, and same-timestamp id ordering" do
      unboxed(fn ->
        p = parameter!(@double)
        ties = parameter!(@double)
        same_ts = parameter!(@double)

        insert!(p, [{1.0, at(1)}, {4.0, at(2)}, {2.5, at(3)}])
        insert!(ties, [{1.0, at(1)}, {9.0, at(2)}, {1.0, at(3)}, {9.0, at(4)}])
        insert!(same_ts, [{5.0, at(1)}])
        insert!(same_ts, [{7.0, at(1)}])

        refresh!("reading_numbers_1m")

        assert %{1 => n} = numbers(p)
        assert {n.min, n.min_at, n.max, n.max_at} == {1.0, us(at(1)), 4.0, us(at(2))}
        assert_in_delta n.sum / n.count, 2.5, 1.0e-12
        assert n.count == 3
        assert {n.first, n.first_at, n.last, n.last_at} == {1.0, us(at(1)), 2.5, us(at(3))}

        assert %{1 => %{min_at: min_at, max_at: max_at}} = numbers(ties)
        assert {min_at, max_at} == {us(at(1)), us(at(2))}

        assert %{1 => %{first: 5.0, last: 7.0}} = numbers(same_ts)
      end)
    end

    test "numeric edge cases: overflow, float8 ints, unscaled scaled, NaN, type mismatch, and enum exclusion" do
      unboxed(fn ->
        huge = parameter!(@double)
        big_int = parameter!(@int)
        scaled = parameter!(%{"type" => "scaled", "scale" => 0.1})
        nan_p = parameter!(@double)
        bad_int = parameter!(@int)
        enum_p = parameter!(@enum)

        big = Integer.pow(2, 53)
        insert!(huge, [{1.0, at(1)}, {1.0e308, at(2)}, {3.0, at(3)}])
        insert!(big_int, [{big, at(1)}, {big + 1, at(2)}])
        insert!(scaled, [{10, at(1)}, {30, at(2)}])
        insert!(nan_p, [{1.0, at(1)}, {3.0, at(3)}])
        insert_sql!(nan_p, "value_float", "'NaN'::float8", at(2))
        insert!(bad_int, [{2.5, at(1)}, {4, at(2)}])
        insert!(enum_p, [{0, at(1)}, {2, at(2)}])

        refresh!("reading_numbers_1m")

        assert %{1 => %{min: 1.0, max: 3.0, count: 2}} = numbers(huge)
        assert %{1 => %{min: m, max: m, count: 2}} = numbers(big_int)
        assert m == big * 1.0

        assert %{1 => s} = numbers(scaled)
        assert {s.min, s.max, s.sum / s.count} == {10.0, 30.0, 20.0}

        assert %{1 => %{min: 1.0, max: 3.0, sum: 4.0, count: 2}} = numbers(nan_p)
        assert %{1 => %{min: 4.0, count: 1}} = numbers(bad_int)
        assert numbers(enum_p) == %{}
      end)
    end

    test "arrays: per-element stats, length at idx 0, growing and shrinking ragged arrays" do
      unboxed(fn ->
        fixed = parameter!(array(@double))
        grow = parameter!(array(@double))
        shrink = parameter!(array(@double))

        insert!(fixed, [{[1.0, 5.0, 9.0], at(1)}, {[3.0, 2.0, 9.0], at(2)}])
        insert!(grow, [{[1.0, 2.0], at(1)}, {[1.0, 2.0, 3.0], at(2)}])
        insert!(shrink, [{[1.0, 2.0, 3.0], at(1)}, {[4.0, 5.0], at(2)}])

        refresh!("reading_numbers_1m")

        assert %{0 => len, 1 => e1, 2 => e2, 3 => e3} = numbers(fixed)
        assert {e1.min, e1.max} == {1.0, 3.0}
        assert {e2.min, e2.max} == {2.0, 5.0}
        assert {e3.min, e3.max} == {9.0, 9.0}
        assert {len.min, len.max, len.count} == {3.0, 3.0, 2}

        assert %{1 => g1, 2 => g2, 3 => g3} = numbers(grow)
        assert {g1.count, g2.count, g3.count} == {2, 2, 1}

        assert %{0 => slen, 3 => se3} = numbers(shrink)
        assert {slen.min, slen.max, slen.count} == {2.0, 3.0, 2}

        assert {slen.first, slen.first_at, slen.last, slen.last_at} ==
                 {3.0, us(at(1)), 2.0, us(at(2))}

        assert {se3.last, se3.last_at} == {3.0, us(at(1))}
      end)
    end

    test "array edge cases: enum array length, 50-elem fixed array, empty array, and type mismatch" do
      unboxed(fn ->
        enum_arr = parameter!(array(@enum))
        wide = parameter!(array(@double))
        empty = parameter!(array(@double))
        bad_arr = parameter!(array(@int))

        insert!(enum_arr, [{[0, 1], at(1)}, {[1], at(2)}])
        insert!(wide, for(s <- 1..3, do: {List.duplicate(s * 1.0, 50), at(s)}))
        insert!(empty, [{[], at(1)}])
        insert!(bad_arr, [{[1, 2.5], at(1)}])

        refresh!("reading_numbers_1m")

        assert %{0 => %{min: 1.0, max: 2.0}} = ea = numbers(enum_arr)
        assert map_size(ea) == 1

        wide_n = numbers(wide)
        assert map_size(wide_n) == 51
        assert %{min: 50.0, max: 50.0, count: 3} = wide_n[0]

        assert %{0 => %{min: +0.0, count: 1}} = em = numbers(empty)
        assert map_size(em) == 1

        assert numbers(bad_arr) == %{}
      end)
    end

    test "elements only up to a declared maxlen of 100, else the length alone" do
      unboxed(fn ->
        at_limit = parameter!(array(@double, 100))
        long = for type <- [@double, @int, @enum], do: parameter!(array(type, 101))

        insert!(at_limit, [{List.duplicate(1.0, 100), at(1)}])
        # by the declaration, not by the reading's length
        for p <- long, do: insert!(p, [{[1, 2, 3], at(1)}])

        refresh!("reading_numbers_1m")
        refresh!("reading_states_1m")

        assert at_limit |> numbers() |> Map.keys() |> Enum.sort() == Enum.to_list(0..100)

        for p <- long do
          assert %{0 => %{min: 3.0, max: 3.0, count: 1}} = n = numbers(p)
          assert map_size(n) == 1
          assert states(p) == %{}
        end
      end)
    end

    test "an unusable maxlen leaves the length, and the refresh works for every parameter" do
      unboxed(fn ->
        unusable = [-1, "5", nil, true, [3, 1000], %{}, Integer.pow(10, 400)]

        declared = [
          Map.delete(array(@double), "maxlen") | Enum.map(unusable, &array(@double, &1))
        ]

        odd = Enum.map(declared, &parameter!/1)
        members = declared |> Enum.with_index() |> Map.new(fn {di, i} -> {"m#{i}", di} end)
        struct = parameter!(%{"type" => "struct", "members" => members})
        healthy = parameter!(array(@double))

        for p <- [healthy | odd], do: insert!(p, [{[1.0, 2.0], at(1)}])
        insert!(struct, [{Map.new(members, fn {name, _} -> {name, [1.0, 2.0]} end), at(1)}])

        refresh!("reading_numbers_1m")
        refresh!("reading_member_numbers_1m")

        for p <- odd, do: assert([{0, %{min: 2.0}}] = p |> numbers() |> Map.to_list())
        assert healthy |> numbers() |> Map.keys() |> Enum.sort() == [0, 1, 2]

        assert struct |> member_numbers() |> Map.keys() |> Enum.sort() ==
                 members |> Map.keys() |> Enum.sort() |> Enum.map(&{&1, 0})
      end)
    end
  end

  # The state rows of a parameter, keyed by {idx, state}.
  defp states(parameter) do
    for row <- rows("reading_states_1m", parameter), into: %{} do
      {{row["idx"], row["state"]},
       %{first_at: row["first_at"], last_at: row["last_at"], count: row["count"]}}
    end
  end

  # Member rows, keyed by {member, idx} for numbers and {member, idx, state}
  # for states.
  defp member_numbers(parameter) do
    for row <- rows("reading_member_numbers_1m", parameter), into: %{} do
      {{row["member"], row["idx"]}, %{min: row["lo"], max: row["hi"], count: row["count"]}}
    end
  end

  defp member_states(parameter) do
    for row <- rows("reading_member_states_1m", parameter), into: %{} do
      {{row["member"], row["idx"], row["state"]}, %{count: row["count"]}}
    end
  end

  defp naive(%DateTime{} = t), do: DateTime.to_naive(t)

  describe "reading_states_1m" do
    test "scalar enums, bools, int exclusion, and malformed enum filtering" do
      unboxed(fn ->
        enum_p = parameter!(@enum)
        bool_p = parameter!(%{"type" => "bool"})
        int_p = parameter!(@int)
        bad_enum = parameter!(@enum)

        insert!(enum_p, [{0, at(1)}, {2, at(2)}, {0, at(3)}])
        insert!(bool_p, [{true, at(1)}, {false, at(2)}, {true, at(3)}])
        insert!(int_p, [{1, at(1)}, {2, at(2)}])
        insert!(bad_enum, [{"broken", at(1)}, {1, at(2)}])

        refresh!("reading_states_1m")

        assert %{{1, 0} => off, {1, 2} => error} = st = states(enum_p)
        assert map_size(st) == 2
        assert off == %{first_at: naive(at(1)), last_at: naive(at(3)), count: 2}
        assert error.count == 1

        assert %{{1, 0} => %{count: 1}, {1, 1} => %{count: 2}} = states(bool_p)
        assert states(int_p) == %{}
        assert states(bad_enum) |> Map.keys() == [{1, 1}]
      end)
    end

    test "enum and bool arrays have states per element" do
      unboxed(fn ->
        enums = parameter!(array(@enum))
        bools = parameter!(array(%{"type" => "bool"}))
        insert!(enums, [{[0, 1], at(1)}, {[1], at(2)}])
        insert!(bools, [{[true, false], at(1)}])

        refresh!("reading_states_1m")

        assert states(enums) |> Map.keys() |> Enum.sort() == [{1, 0}, {1, 1}, {2, 1}]
        assert states(bools) |> Map.keys() |> Enum.sort() == [{1, 1}, {2, 0}]
      end)
    end
  end

  @struct %{
    "type" => "struct",
    "members" => %{
      "temperature" => @double,
      "count" => @int,
      "mode" => @enum,
      "spectrum" => %{"type" => "array", "members" => @double, "maxlen" => 50},
      "waveform" => %{"type" => "array", "members" => @double, "maxlen" => 101},
      "bits" => %{"type" => "array", "members" => %{"type" => "bool"}, "maxlen" => 101},
      "limits" => %{"type" => "struct", "members" => %{"lo" => @double}}
    }
  }

  @hour ~U[2026-01-05 10:00:00.000000Z]
  defp at_minute(m, s \\ 0), do: DateTime.add(@hour, m * 60 + s, :second)

  # The 1-minute rows of a view rolled up to hours in Elixir: the lowest of
  # the minima, the earliest on a tie, and so on.
  defp hourly_from_minutes(rows, keys) do
    rows
    |> Enum.group_by(fn row ->
      [row["parameter_id"], %{row["bucket"] | minute: 0}] ++ Enum.map(keys, &row[&1])
    end)
    |> Map.new(fn {key, rows} -> {key, rollup(rows)} end)
  end

  defp rollup([%{"lo" => _} | _] = rows) do
    lo = Enum.min_by(rows, &{&1["lo"], &1["lo_us"]})
    hi = Enum.max_by(rows, &{&1["hi"], -&1["hi_us"]})
    first = Enum.min_by(rows, & &1["first_us"])
    last = Enum.max_by(rows, & &1["last_us"])

    %{
      "sum" => rows |> Enum.map(& &1["sum"]) |> Enum.sum(),
      "count" => rows |> Enum.map(& &1["count"]) |> Enum.sum()
    }
    |> Map.merge(Map.take(lo, ["lo", "lo_us"]))
    |> Map.merge(Map.take(hi, ["hi", "hi_us"]))
    |> Map.merge(Map.take(first, ["first", "first_us"]))
    |> Map.merge(Map.take(last, ["last", "last_us"]))
  end

  defp rollup(rows) do
    %{
      "first_at" => rows |> Enum.map(& &1["first_at"]) |> Enum.min(NaiveDateTime),
      "last_at" => rows |> Enum.map(& &1["last_at"]) |> Enum.max(NaiveDateTime),
      "count" => rows |> Enum.map(& &1["count"]) |> Enum.sum()
    }
  end

  defp hourly(rows, keys) do
    Map.new(rows, fn row ->
      {[row["parameter_id"], row["bucket"]] ++ Enum.map(keys, &row[&1]),
       Map.drop(row, ["parameter_id", "bucket" | keys])}
    end)
  end

  # sums of float sums only match within rounding
  defp assert_same_rollup(expected, actual) do
    assert Map.keys(expected) |> Enum.sort() == Map.keys(actual) |> Enum.sort()

    for {key, want} <- expected do
      got = actual[key]
      assert Map.delete(got, "sum") == Map.delete(want, "sum")
      if want["sum"], do: assert_in_delta(got["sum"], want["sum"], 1.0e-9)
    end
  end

  describe "1-hour tier" do
    test "1-hour buckets equal the same hours rolled up from the 1-minute tier" do
      unboxed(fn ->
        double = parameter!(@double)
        enum = parameter!(@enum)
        struct = parameter!(@struct)

        # rounded, so that minutes of an hour share their extremes
        insert!(
          double,
          for(m <- 0..119, do: {Float.round(:math.sin(m / 7) * 10), at_minute(m, 7)})
        )

        insert!(enum, for(m <- 0..119, do: {rem(m, 3), at_minute(m, 11)}))

        insert!(
          struct,
          for(m <- 0..119, do: {%{"temperature" => m / 3, "mode" => rem(m, 2)}, at_minute(m, 3)})
        )

        for kind <-
              ~w(reading_numbers reading_states reading_member_numbers reading_member_states) do
          refresh!("#{kind}_1m")
          refresh!("#{kind}_1h")
        end

        cases = [
          {double, "reading_numbers", ["idx"]},
          {enum, "reading_states", ["idx", "state"]},
          {struct, "reading_member_numbers", ["member", "idx"]},
          {struct, "reading_member_states", ["member", "idx", "state"]}
        ]

        for {p, kind, keys} <- cases do
          minutes = rows("#{kind}_1m", p)
          hours = rows("#{kind}_1h", p)
          assert length(hours) > 1
          assert_same_rollup(hourly_from_minutes(minutes, keys), hourly(hours, keys))
        end
      end)
    end

    test "every view has a refresh policy, oldest first, and the large ones a columnstore policy" do
      unboxed(fn ->
        %{rows: rows} =
          SecantService.Repo.query!("""
          SELECT hypertable_name, proc_name, config ->> 'refresh_newest_first',
            config ->> 'compress_after', schedule_interval::text
          FROM timescaledb_information.jobs
          WHERE hypertable_name LIKE 'reading\\_%'
          ORDER BY 1, 2
          """)

        views = AggregateViews.views()

        refresh =
          for [v, "policy_refresh_continuous_aggregate", newest, _, _] <- rows, do: {v, newest}

        columnstore =
          for [v, "policy_compression", _, after_, every] <- rows, do: {v, after_, every}

        assert length(rows) == 13
        assert Enum.sort(refresh) == views |> Enum.sort() |> Enum.map(&{&1, "false"})

        minute_views = Enum.filter(views, &String.ends_with?(&1, "_1m"))

        assert Enum.sort(columnstore) ==
                 Enum.sort([
                   {"reading_numbers_1h", "1 day", "06:00:00"}
                   | Enum.map(minute_views, &{&1, "06:00:00", "01:00:00"})
                 ])
      end)
    end

    test "1-minute views have 1-day chunks, 1-hour views 10-day chunks" do
      unboxed(fn ->
        %{rows: rows} =
          SecantService.Repo.query!("""
          SELECT c.view_name, extract(day FROM d.time_interval)::int
          FROM timescaledb_information.continuous_aggregates c
          JOIN timescaledb_information.dimensions d
            ON d.hypertable_schema = c.materialization_hypertable_schema
            AND d.hypertable_name = c.materialization_hypertable_name
          WHERE c.view_name LIKE 'reading\\_%'
          """)

        assert Map.new(rows, &List.to_tuple/1) ==
                 Map.new(
                   AggregateViews.views(),
                   &{&1, if(String.ends_with?(&1, "_1m"), do: 1, else: 10)}
                 )
      end)
    end

    test "a late reading reaches both tiers once they are compressed" do
      unboxed(fn ->
        p = parameter!(@double)
        other = parameter!(@double)

        refresh = fn ->
          refresh!("reading_numbers_1m")
          refresh!("reading_numbers_1h")
        end

        for q <- [p, other], do: insert!(q, for(m <- 0..59, do: {m * 1.0, at_minute(m)}))
        refresh.()

        for view <- ["reading_numbers_1m", "reading_numbers_1h"] do
          %{num_rows: chunks} =
            SecantService.Repo.query!(
              "SELECT compress_chunk(c) FROM show_chunks($1::text::regclass) c",
              [view]
            )

          assert chunks > 0
        end

        untouched = rows("reading_numbers_1m", other)
        insert!(p, [{99.0, at_minute(5, 30)}])
        refresh.()

        minute = Enum.find(rows("reading_numbers_1m", p), &(&1["hi"] == 99.0))
        assert %{"count" => 2, "lo" => 5.0, "first" => 5.0, "last" => 99.0} = minute
        assert minute["last_us"] == us(at_minute(5, 30))

        assert [%{"count" => 61, "hi" => 99.0, "last" => 59.0}] = rows("reading_numbers_1h", p)
        assert rows("reading_numbers_1m", other) == untouched
        assert [%{"count" => 60, "hi" => 59.0}] = rows("reading_numbers_1h", other)
      end)
    end

    test "an hour refreshed while its minutes were incomplete is corrected by the next refresh" do
      unboxed(fn ->
        p = parameter!(@double)
        insert!(p, [{1.0, at_minute(5)}, {2.0, at_minute(40)}])

        refresh!("reading_numbers_1m", at_minute(0), at_minute(30))
        refresh!("reading_numbers_1h")
        refresh!("reading_numbers_1m")

        assert [%{"count" => 1}] = rows("reading_numbers_1h", p)

        refresh!("reading_numbers_1h")
        assert [%{"count" => 2}] = rows("reading_numbers_1h", p)
      end)
    end
  end

  describe "kept up to date" do
    test "a deleted parameter's buckets are gone from every tier after a refresh" do
      unboxed(fn ->
        double = parameter!(@double)
        enum = parameter!(@enum)
        struct = parameter!(@struct)
        insert!(double, [{1.0, at_minute(1)}, {2.0, at_minute(70)}])
        insert!(enum, [{1, at_minute(1)}, {2, at_minute(70)}])
        insert!(struct, [{%{"temperature" => 1.0, "mode" => 1}, at_minute(1)}])

        refresh_all = fn ->
          Enum.each(AggregateViews.views(), &refresh!/1)
        end

        refresh_all.()

        params = %{
          "reading_numbers" => double,
          "reading_states" => enum,
          "reading_member_numbers" => struct,
          "reading_member_states" => struct
        }

        for {kind, p} <- params, tier <- ["1m", "1h"] do
          assert rows("#{kind}_#{tier}", p) != [], "#{kind}_#{tier} has no rows to delete"
        end

        SecantService.Repo.query!("DELETE FROM parameters WHERE id = ANY($1)", [
          [double.id, enum.id, struct.id]
        ])

        refresh_all.()

        for {kind, p} <- params, tier <- ["1m", "1h"] do
          assert rows("#{kind}_#{tier}", p) == [], "#{kind}_#{tier} still has rows"
        end
      end)
    end

    test "a late reading in an already refreshed bucket appears in both tiers after the next refresh" do
      unboxed(fn ->
        p = parameter!(@double)
        insert!(p, [{1.0, at_minute(5)}])
        refresh!("reading_numbers_1m")
        refresh!("reading_numbers_1h")

        insert!(p, [{9.0, at_minute(5, 30)}])
        refresh!("reading_numbers_1m")
        refresh!("reading_numbers_1h")

        assert [%{"count" => 2, "hi" => 9.0}] = rows("reading_numbers_1m", p)
        assert [%{"count" => 2, "hi" => 9.0}] = rows("reading_numbers_1h", p)
      end)
    end
  end

  describe "member views" do
    test "struct and tuple members are aggregated while nested structs are excluded" do
      unboxed(fn ->
        struct_p = parameter!(@struct)
        tuple_p = parameter!(%{"type" => "tuple", "members" => [@double, @enum]})

        range = %{"type" => "struct", "members" => %{"lo" => @double}}

        deep =
          parameter!(%{
            "type" => "struct",
            "members" => %{"limits" => %{"type" => "struct", "members" => %{"range" => range}}}
          })

        insert!(struct_p, [
          {%{
             "temperature" => 1.5,
             "count" => 3,
             "mode" => 1,
             "spectrum" => [1.0, 2.0],
             "waveform" => [1.0, 2.0, 3.0],
             "bits" => [true, false],
             "limits" => %{"lo" => 0.0}
           }, at(1)}
        ])

        insert!(tuple_p, [{[2.5, 1], at(1)}])
        insert!(deep, [{%{"limits" => %{"range" => %{"lo" => 1.0}}}, at(1)}])

        refresh!("reading_member_numbers_1m")
        refresh!("reading_member_states_1m")

        assert member_numbers(struct_p) |> Map.keys() |> Enum.sort() == [
                 {"bits", 0},
                 {"count", 1},
                 {"spectrum", 0},
                 {"spectrum", 1},
                 {"spectrum", 2},
                 {"temperature", 1},
                 {"waveform", 0}
               ]

        assert %{min: 2.0, max: 2.0} = member_numbers(struct_p)[{"spectrum", 0}]
        assert member_states(struct_p) |> Map.keys() == [{"mode", 1, 1}]

        assert %{{"0", 1} => %{min: 2.5}} = member_numbers(tuple_p)
        assert member_states(tuple_p) |> Map.keys() == [{"1", 1, 1}]

        assert member_numbers(deep) == %{}
        assert member_states(deep) == %{}
      end)
    end

    test "invalid member values, wrong shapes, and out-of-range numbers/enums are left out" do
      unboxed(fn ->
        bad_val = parameter!(@struct)
        overflow = parameter!(@struct)
        bad_shape_s = parameter!(@struct)
        bad_shape_t = parameter!(%{"type" => "tuple", "members" => [@double]})
        bad_enum = parameter!(@struct)

        insert!(bad_val, [
          {%{"temperature" => "hot", "mode" => 1}, at(1)},
          {%{"temperature" => 2.0, "mode" => 1}, at(2)}
        ])

        insert!(overflow, [
          {%{"temperature" => 1.0}, at(1)},
          {%{"temperature" => Integer.pow(10, 400)}, at(2)}
        ])

        insert_sql!(
          overflow,
          "value_json",
          ~s|'{"value": {"temperature": 1e-400}}'::jsonb|,
          at(3)
        )

        insert!(bad_shape_s, [{[1.0, 2.0], at(1)}, {%{"temperature" => 4.0}, at(2)}])
        insert!(bad_shape_t, [{%{"0" => 1.0}, at(1)}, {[5.0], at(2)}])

        insert!(bad_enum, [
          {%{"mode" => 1.5}, at(1)},
          {%{"mode" => Integer.pow(10, 30)}, at(2)},
          {%{"mode" => 2}, at(3)}
        ])

        refresh!("reading_member_numbers_1m")
        refresh!("reading_member_states_1m")

        assert %{{"temperature", 1} => %{count: 1}} = member_numbers(bad_val)
        assert %{{"mode", 1, 1} => %{count: 2}} = member_states(bad_val)
        assert %{{"temperature", 1} => %{min: 1.0, max: 1.0, count: 1}} = member_numbers(overflow)
        assert member_numbers(bad_shape_s) |> Map.keys() == [{"temperature", 1}]
        assert member_numbers(bad_shape_t) |> Map.keys() == [{"0", 1}]
        assert member_states(bad_enum) |> Map.keys() == [{"mode", 1, 2}]
      end)
    end

    test "integer, array-int, and whole-number float member coercion and filtering" do
      unboxed(fn ->
        frac_int = parameter!(@struct)
        big_int = parameter!(@struct)

        bad_arr =
          parameter!(%{"type" => "struct", "members" => %{"ints" => array(@int), "t" => @double}})

        whole_floats =
          parameter!(%{
            "type" => "struct",
            "members" => %{"count" => @int, "ints" => array(@int), "mode" => @enum}
          })

        insert!(frac_int, [{%{"count" => 2.5}, at(1)}, {%{"count" => 3}, at(2)}])
        insert!(big_int, [{%{"count" => Integer.pow(10, 20)}, at(1)}, {%{"count" => 3}, at(2)}])

        insert!(bad_arr, [
          {%{"ints" => [1, 2.5], "t" => 1.0}, at(1)},
          {%{"ints" => [4], "t" => 2.0}, at(2)}
        ])

        insert!(whole_floats, [
          {%{"count" => 2.0, "ints" => [1, 1000.0], "mode" => 1.0}, at(1)},
          {%{"count" => 3, "ints" => [1, 2], "mode" => 1}, at(2)}
        ])

        refresh!("reading_member_numbers_1m")
        refresh!("reading_member_states_1m")

        assert %{{"count", 1} => %{min: 3.0, count: 1}} = member_numbers(frac_int)
        assert %{{"count", 1} => %{min: 3.0, count: 1}} = member_numbers(big_int)

        assert %{
                 {"ints", 0} => %{count: 1},
                 {"ints", 1} => %{min: 4.0, count: 1},
                 {"t", 1} => %{count: 2}
               } =
                 bad_nums = member_numbers(bad_arr)

        assert map_size(bad_nums) == 3

        assert %{
                 {"count", 1} => %{min: 2.0, count: 2},
                 {"ints", 0} => %{count: 2},
                 {"ints", 2} => %{min: 2.0, max: 1000.0}
               } = member_numbers(whole_floats)

        assert %{{"mode", 1, 1} => %{count: 2}} = member_states(whole_floats)
      end)
    end

    test "extreme and subnormal doubles in double array members" do
      unboxed(fn ->
        max_d = parameter!(%{"type" => "struct", "members" => %{"d" => array(@double)}})
        sub_d = parameter!(%{"type" => "struct", "members" => %{"d" => array(@double)}})

        insert!(max_d, [{%{"d" => [1.0, trunc(1.797_693_134_862_315_7e308)]}, at(1)}])
        insert!(sub_d, [{%{"d" => [1.0, 5.0e-324]}, at(1)}])

        refresh!("reading_member_numbers_1m")

        assert %{{"d", 0} => %{min: 2.0}, {"d", 1} => %{min: 1.0}} =
                 max_nums = member_numbers(max_d)

        refute Map.has_key?(max_nums, {"d", 2})

        assert %{{"d", 0} => %{min: 2.0}, {"d", 1} => %{min: 1.0}, {"d", 2} => %{min: 5.0e-324}} =
                 member_numbers(sub_d)
      end)
    end
  end
end
