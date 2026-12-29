defmodule SecantService.AcquisitionData do
  @moduledoc """
  Reading recorded and in-progress acquisition data back (see
  `SecantService.AcquisitionRecorder` for how it is recorded).

  Reads are transparent with respect to storage state: finalised (`:done`)
  cycles are read from `acquisition_channel_data`, while `:open` and
  `:pending` cycles are joined on the fly from `acquisition_channel_chunks`
  and cut at the shortest channel so all requested channels stay aligned by
  index. If a cycle finalises between reading the cycle header and reading
  its chunks, the reader falls back to `acquisition_channel_data` so plots
  never flash empty during the handoff.

  ## Time channel (`t`) timestamps

  SECoP nodes may report `t` either as relative seconds since acquisition
  start (`0.0, 0.01, ...`) or as absolute Unix epoch seconds
  (`1_700_000_100.0, ...`). For each cycle, the first finite sample `t0` of
  the `t` channel selects the mode: if `t0 >= 946_684_800.0` (2000-01-01 UTC)
  and `cycle.started_at` is also on or after 2000-01-01 UTC, `t` is treated
  as absolute Unix seconds; otherwise `t` is treated as relative seconds added
  to `origin(cycle)` (`cycle.acquisition` when positive, else
  `cycle.started_at`). Non-finite `t` samples (`NaN` / infinity) are omitted.
  """
  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias SecantService.AcquisitionData.Decode
  alias SecantService.PlotDB.History
  alias SecantService.PlotDB.Thinning
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.AcquisitionChannelChunk
  alias SecantService.SecNodes.AcquisitionChannelData
  alias SecantService.SecNodes.AcquisitionCycle

  # 2000-01-01T00:00:00Z in Unix seconds
  @absolute_epoch_threshold 946_684_800.0
  @absolute_epoch_threshold_s 946_684_800

  # Default point budget for time-series plots (matches PlotDB.History)
  @time_budget 4_000
  # Default point budget for x-y plots (matches PlotDB.XY)
  @xy_budget 20_000
  # Number of cycles fetched per DB batch to keep BEAM memory flat
  @cycle_batch_size 20

  @doc """
  Whether `source` (`%{sec_node_id, controller}`) has any recorded or
  in-progress acquisition samples.
  """
  def has_data?(%{sec_node_id: sec_node_id, controller: controller}),
    do: SecNodes.controller_has_acquisition_data?(sec_node_id, controller)

  def has_data?(_source), do: false

  @doc """
  The channels of `roles` of a cycle as rows `[t_us, v1, ..., vn]`, one per
  sample index in index order, where `t_us` is in microseconds since the Unix
  epoch (handling both relative and absolute `t` channels) and `v1..vn` are
  the values of `roles` in that order. This is the shape of
  `SecantService.PlotDB.XY.aligned/2`.

  Works transparently for `:done`, `:pending`, and `:open` cycles. Reads the
  thinned samples (at most ~20 000 rows) unless `full: true`. A sample whose
  time is not a number (NaN) is left out; other values that are NaN are nil.

  Channels need not have the same number of samples (some get one only for
  some records), so the channels of a complete cycle line up by index only
  when their lengths match. Unfinished and incomplete cycles are cut at their
  shortest channel, since their channels may lack the latest samples.

  Errors: `:not_found` (no such cycle), `:no_time_channel` (no `t` channel
  stored), `:not_aligned` (a channel of `roles` is missing, not
  one-dimensional, or — for complete cycles — of another length).
  """
  def aligned_rows(cycle_id, roles, opts \\ []) when is_list(roles) do
    full? = Keyword.get(opts, :full, false)

    case SecNodes.get_acquisition_cycle(cycle_id, not_found_error?: false) do
      {:ok, %{} = cycle} ->
        case load_single_cycle(cycle, roles, full?) do
          {:ok, numbers_by_role, _meta} ->
            {:ok, build_rows(cycle, roles, numbers_by_role)}

          {:error, _} = error ->
            error
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc """
  Single-channel time-series samples for `source` (`%{sec_node_id,
  controller, role}`) overlapping `[from_ms, to_ms]` (Unix milliseconds,
  either bound may be `nil`), returned in `PlotDB.History` window shape:
  `%{values, timestamps, aggregated, bucket_ms}`.

  Finalised cycles are read in bounded batches using `:thin` copies (or
  `:data` of short channels, which have no copy, and when zoomed into a
  sub-range of a single large cycle), unfinished
  cycles are joined transparently from chunks, each cycle is thinned to its
  proportional share of `budget` (default #{@time_budget}) via
  `Thinning.minmax/2`, and a `[break_ms, nil]` point is inserted between
  separate cycles so charts break lines across idle intervals.
  """
  def time_window(
        %{sec_node_id: sec_node_id, controller: controller, role: role},
        from_ms,
        to_ms,
        opts \\ []
      ) do
    budget = opts |> Keyword.get(:budget, @time_budget) |> max(2)
    batch_size = opts |> Keyword.get(:batch_size, @cycle_batch_size) |> max(1)

    cycles =
      sec_node_id
      |> SecNodes.controller_cycles_in_window!(controller, ms_to_dt(from_ms), ms_to_end_dt(to_ms))
      |> Enum.reject(&empty_done?/1)

    case cycles do
      [] ->
        empty_time_window()

      cycles ->
        full_single? = single_cycle_zoom_full?(cycles, from_ms, to_ms)
        budgets = allocate_budgets(cycles, budget)

        {cycle_series, any_thinned?} =
          cycles
          |> Enum.zip(budgets)
          |> Enum.chunk_every(batch_size)
          |> Enum.reduce({[], false}, fn batch, {acc_series, thinned_acc} ->
            batch_cycles = Enum.map(batch, &elem(&1, 0))
            loaded = load_cycles_batch(batch_cycles, [role], full_single?)

            Enum.reduce(batch, {acc_series, thinned_acc}, fn {cycle, cyc_budget}, {acc, t_acc} ->
              case Map.get(loaded, cycle.id) do
                {:ok, numbers_by_role, meta} ->
                  {points, cyc_thinned?} =
                    extract_time_points(
                      cycle,
                      role,
                      numbers_by_role,
                      from_ms,
                      to_ms,
                      cyc_budget,
                      meta
                    )

                  if points == [] do
                    {acc, t_acc or cyc_thinned?}
                  else
                    {[points | acc], t_acc or cyc_thinned?}
                  end

                _ ->
                  {acc, t_acc}
              end
            end)
          end)

        series_in_order = Enum.reverse(cycle_series)
        {timestamps, values, real_count} = join_with_cycle_breaks(series_in_order)

        {aggregated, bucket_ms} =
          compute_time_resolution(any_thinned?, timestamps, real_count)

        %{
          values: values,
          timestamps: timestamps,
          aggregated: aggregated,
          bucket_ms: bucket_ms
        }
    end
  end

  @doc """
  Aligned `[t_us, y, x]` rows for an x–y pair `source` (`%{sec_node_id,
  controller, x_role, y_role}`) in `(from_us, to_us]` (Unix microseconds),
  matching the output shape and thinning contract of
  `SecantService.PlotDB.XY.aligned/2`.

  Options:
    * `:max` — maximum rows returned (default #{@xy_budget}, minimum 2);
    * `:positive` — indices into `[y, x]` (`0` for `y`, `1` for `x`) that
      must be strictly positive (for log axes);
    * `:batch_size` — cycles loaded per DB batch (default #{@cycle_batch_size}).
  """
  def xy_window(
        %{sec_node_id: sec_node_id, controller: controller, x_role: x_role, y_role: y_role},
        from_us,
        to_us,
        opts \\ []
      )
      when is_integer(from_us) and is_integer(to_us) do
    max_rows = opts |> Keyword.get(:max, @xy_budget) |> max(2)
    positive = MapSet.new(Keyword.get(opts, :positive, []))
    batch_size = opts |> Keyword.get(:batch_size, @cycle_batch_size) |> max(1)
    y_pos? = MapSet.member?(positive, 0)
    x_pos? = MapSet.member?(positive, 1)

    cycles =
      sec_node_id
      |> SecNodes.controller_cycles_in_window!(controller, us_to_dt(from_us), us_to_dt(to_us))
      |> Enum.reject(&empty_done?/1)

    case cycles do
      [] ->
        []

      cycles ->
        full_single? = single_cycle_zoom_full?(cycles, div(from_us, 1_000), div(to_us, 1_000))
        budgets = allocate_budgets(cycles, max_rows)

        rows =
          cycles
          |> Enum.zip(budgets)
          |> Enum.chunk_every(batch_size)
          |> Enum.flat_map(fn batch ->
            batch_cycles = Enum.map(batch, &elem(&1, 0))
            loaded = load_cycles_batch(batch_cycles, [y_role, x_role], full_single?)

            Enum.flat_map(batch, fn {cycle, cyc_budget} ->
              case Map.get(loaded, cycle.id) do
                {:ok, numbers_by_role, _meta} ->
                  cycle
                  |> build_xy_rows(
                    y_role,
                    x_role,
                    numbers_by_role,
                    from_us,
                    to_us,
                    y_pos?,
                    x_pos?
                  )
                  |> uniform_stride(cyc_budget)

                _ ->
                  []
              end
            end)
          end)

        uniform_stride(rows, max_rows)
    end
  end

  # ---------------------------------------------------------------------------
  # Transparent cycle loading (single + batched)
  # ---------------------------------------------------------------------------

  defp load_single_cycle(%{state: :done} = cycle, roles, full?) do
    wanted = Enum.uniq(["t" | roles])
    [cycle.id] |> channel_rows(wanted, full?) |> decode_channel_data_rows(roles, full?, cycle)
  end

  defp load_single_cycle(cycle, roles, full?) do
    wanted = Enum.uniq(["t" | roles])

    chunks =
      from(ch in AcquisitionChannelChunk,
        where: ch.cycle_id == ^cycle.id and ch.role in ^wanted,
        order_by: [asc: ch.start]
      )
      |> Repo.all()

    case chunks do
      [] ->
        # Race-free finalisation handoff: Finaliser may have just moved chunks
        # to acquisition_channel_data and marked the cycle :done (and complete
        # or not: read it again).
        [finalised] = finalised([cycle])
        load_single_cycle(%{finalised | state: :done}, roles, full?)

      chunks ->
        decode_chunk_rows(cycle, chunks, roles, full?)
    end
  end

  defp load_cycles_batch(cycles, roles, full?) do
    wanted = Enum.uniq(["t" | roles])
    {done_cycles, unfinished_cycles} = Enum.split_with(cycles, &(&1.state == :done))

    done_map = load_done_batch(done_cycles, wanted, roles, full?)

    {unfinished_map, fallback_cycles} =
      load_unfinished_batch(unfinished_cycles, wanted, roles, full?)

    fallback_map =
      if fallback_cycles == [] do
        %{}
      else
        load_done_batch(finalised(fallback_cycles), wanted, roles, full?)
      end

    done_map |> Map.merge(unfinished_map) |> Map.merge(fallback_map)
  end

  # cycles whose chunks were gone when read: the Finaliser has just stored
  # them, so read their final `complete` (each kept as it was if not found)
  defp finalised(cycles) do
    ids = Enum.map(cycles, & &1.id)

    fresh =
      AcquisitionCycle
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!()
      |> Map.new(&{&1.id, &1})

    Enum.map(cycles, &Map.get(fresh, &1.id, &1))
  end

  defp load_done_batch([], _wanted, _roles, _full?), do: %{}

  defp load_done_batch(cycles, wanted, roles, full?) do
    rows_by_cycle =
      cycles |> Enum.map(& &1.id) |> channel_rows(wanted, full?) |> Enum.group_by(& &1.cycle_id)

    Map.new(cycles, fn cycle ->
      rows = Map.get(rows_by_cycle, cycle.id, [])
      {cycle.id, decode_channel_data_rows(rows, roles, full?, cycle)}
    end)
  end

  # The stored channels with either all samples or the thinned ones in
  # `samples`. A channel thinned with stride 1 has no thinned copy: its
  # samples are its data. Only one of the two is ever sent for a channel, so
  # an overview never loads the data of a long one.
  defp channel_rows(cycle_ids, wanted, full?) do
    rows =
      from(ch in AcquisitionChannelData,
        where: ch.cycle_id in ^cycle_ids and ch.role in ^wanted,
        select: map(ch, [:cycle_id, :role, :elementtype, :encoding, :len, :thin_stride])
      )

    rows =
      if full? do
        from(ch in rows, select_merge: %{samples: ch.data})
      else
        from(ch in rows,
          select_merge: %{
            samples:
              fragment("CASE WHEN ? = 1 THEN ? ELSE ? END", ch.thin_stride, ch.data, ch.thin)
          }
        )
      end

    Repo.all(rows)
  end

  defp load_unfinished_batch([], _wanted, _roles, _full?), do: {%{}, []}

  defp load_unfinished_batch(cycles, wanted, roles, full?) do
    ids = Enum.map(cycles, & &1.id)

    chunks_by_cycle =
      from(ch in AcquisitionChannelChunk,
        where: ch.cycle_id in ^ids and ch.role in ^wanted,
        order_by: [asc: ch.cycle_id, asc: ch.start]
      )
      |> Repo.all()
      |> Enum.group_by(& &1.cycle_id)

    Enum.reduce(cycles, {%{}, []}, fn cycle, {acc, fallbacks} ->
      case Map.get(chunks_by_cycle, cycle.id, []) do
        [] ->
          {acc, [cycle | fallbacks]}

        chunks ->
          {Map.put(acc, cycle.id, decode_chunk_rows(cycle, chunks, roles, full?)), fallbacks}
      end
    end)
  end

  # Channels need not have the same number of samples, so those of a complete
  # cycle line up by index only when their lengths match. An incomplete
  # cycle's channels may lack their last samples: they are cut at the
  # shortest of them.
  defp decode_channel_data_rows(rows, roles, full?, cycle) do
    by_role = Map.new(rows, &{&1.role, &1})
    cut? = cycle.complete != true

    with {:ok, t} <- fetch_time(by_role),
         {:ok, channels} <- fetch_channels(by_role, roles),
         :ok <- aligned([t | channels], full?, cut?) do
      unique = Enum.uniq_by([t | channels], & &1.role)
      numbers_by_role = unique |> Map.new(&{&1.role, numbers(&1, full?)}) |> cut_at_shortest()

      thinned? =
        not full? and
          Enum.any?(unique, &(is_integer(&1.thin_stride) and &1.thin_stride > 1))

      {:ok, numbers_by_role, %{thinned?: thinned?}}
    end
  end

  defp decode_chunk_rows(cycle, chunks, roles, full?) do
    acq_id = select_chunk_acquisition(cycle, chunks)
    filtered = Enum.filter(chunks, &(&1.acquisition == acq_id))
    by_role_chunks = Enum.group_by(filtered, & &1.role)
    wanted = Enum.uniq(["t" | roles])

    with {:ok, _} <- fetch_time(by_role_chunks),
         {:ok, _} <- fetch_channels(by_role_chunks, roles),
         {:ok, joined_by_role} <- join_chunk_roles(by_role_chunks, wanted),
         {:ok, cut} <- chunk_cut(joined_by_role, cycle) do
      if cut == 0 do
        {:ok, Map.new(wanted, &{&1, []}), %{thinned?: false}}
      else
        stride = if full?, do: 1, else: Decode.thin_stride(cut)

        numbers_by_role =
          Map.new(joined_by_role, fn {role, stored} ->
            trimmed = Decode.take(stored, cut)

            vals =
              if stride > 1 do
                {_s, thin_bin} = Decode.thin(trimmed, stride)
                Decode.to_numbers("<f8", thin_bin)
              else
                Decode.to_numbers(trimmed.elementtype, trimmed.data)
              end

            {role, vals}
          end)

        {:ok, numbers_by_role, %{thinned?: stride > 1}}
      end
    end
  end

  # where the joined channels are cut: at the shortest, unless the cycle is
  # complete (awaiting the Finaliser), whose channels must match in length
  defp chunk_cut(joined_by_role, cycle) do
    lengths = joined_by_role |> Map.values() |> Enum.map(fn %{len: [n]} -> n end)

    case Enum.uniq(lengths) do
      [n] -> {:ok, n}
      _ when cycle.complete == true -> {:error, :not_aligned}
      _ -> {:ok, Enum.min(lengths)}
    end
  end

  defp select_chunk_acquisition(%{acquisition: id}, _chunks) when is_number(id), do: id

  defp select_chunk_acquisition(_cycle, chunks) do
    chunks |> Enum.map(& &1.acquisition) |> Enum.min()
  end

  defp join_chunk_roles(by_role_chunks, wanted) do
    Enum.reduce_while(wanted, {:ok, %{}}, fn role, {:ok, acc} ->
      case Decode.join(Map.fetch!(by_role_chunks, role)) do
        %{len: [_]} = joined -> {:cont, {:ok, Map.put(acc, role, joined)}}
        _ -> {:halt, {:error, :not_aligned}}
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Timestamp conversion (relative vs. absolute t channel) & row builders
  # ---------------------------------------------------------------------------

  defp timestamp_converter(cycle, times) do
    first_t = Enum.find(times, &is_number/1)
    started_s = DateTime.to_unix(cycle.started_at, :second)

    if is_number(first_t) and first_t >= @absolute_epoch_threshold and
         started_s >= @absolute_epoch_threshold_s do
      fn t -> round(t * 1_000_000) end
    else
      start_us = origin(cycle)
      fn t -> start_us + round(t * 1_000_000) end
    end
  end

  # the node's start of the acquisition (its id), or else the cycle's start
  defp origin(%{acquisition: id}) when is_number(id) and id > 0, do: round(id * 1_000_000)
  defp origin(cycle), do: DateTime.to_unix(cycle.started_at, :microsecond)

  defp build_rows(cycle, roles, numbers_by_role) do
    times = Map.fetch!(numbers_by_role, "t")
    value_lists = Enum.map(roles, &Map.fetch!(numbers_by_role, &1))
    to_us = timestamp_converter(cycle, times)

    [times | value_lists]
    |> Enum.zip_with(& &1)
    |> Enum.flat_map(fn
      [t | vs] when is_number(t) -> [[to_us.(t) | vs]]
      _ -> []
    end)
  end

  defp build_xy_rows(cycle, y_role, x_role, numbers_by_role, from_us, to_us, y_pos?, x_pos?) do
    times = Map.fetch!(numbers_by_role, "t")
    ys = Map.fetch!(numbers_by_role, y_role)
    xs = Map.fetch!(numbers_by_role, x_role)
    to_us_fn = timestamp_converter(cycle, times)

    [times, ys, xs]
    |> Enum.zip_with(& &1)
    |> Enum.flat_map(fn
      [t, y, x] when is_number(t) and is_number(y) and is_number(x) ->
        t_us = to_us_fn.(t)

        if t_us > from_us and t_us <= to_us and (not y_pos? or y > 0) and (not x_pos? or x > 0) do
          [[t_us, y, x]]
        else
          []
        end

      _ ->
        []
    end)
  end

  defp extract_time_points(cycle, role, numbers_by_role, from_ms, to_ms, budget, meta) do
    times = Map.fetch!(numbers_by_role, "t")
    vals = Map.fetch!(numbers_by_role, role)
    to_us = timestamp_converter(cycle, times)

    points =
      times
      |> Enum.zip(vals)
      |> Enum.flat_map(fn
        {t, v} when is_number(t) and is_number(v) ->
          ms = div(to_us.(t), 1_000)

          if (is_nil(from_ms) or ms >= from_ms) and (is_nil(to_ms) or ms <= to_ms) do
            [{ms, v}]
          else
            []
          end

        _ ->
          []
      end)

    buckets = max(div(budget, 2), 1)
    exceeded? = length(points) > 2 * buckets
    thinned = if exceeded?, do: Thinning.minmax(points, buckets), else: points
    {thinned, meta.thinned? or exceeded?}
  end

  # ---------------------------------------------------------------------------
  # Window helpers: budgets, cycle breaks, resolution, uniform stride
  # ---------------------------------------------------------------------------

  defp empty_time_window,
    do: %{values: [], timestamps: [], aggregated: false, bucket_ms: nil}

  defp empty_done?(%{state: :done, sample_count: 0}), do: true
  defp empty_done?(_cycle), do: false

  # Only read raw `:data` when zoomed into a sub-range of a single completed
  # cycle whose pre-thinned copy would be coarser than full resolution.
  defp single_cycle_zoom_full?(
         [%{state: :done, started_at: started_at, ended_at: ended_at} = cycle],
         from_ms,
         to_ms
       )
       when is_number(from_ms) and is_number(to_ms) and ended_at != nil do
    needs_unthinned? =
      is_nil(cycle.sample_count) or cycle.sample_count > Decode.thin_points()

    cycle_span_ms = max(DateTime.diff(ended_at, started_at, :millisecond), 1)
    window_span_ms = max(trunc(to_ms) - trunc(from_ms), 1)
    needs_unthinned? and window_span_ms < cycle_span_ms
  end

  defp single_cycle_zoom_full?(_cycles, _from_ms, _to_ms), do: false

  defp allocate_budgets([_single], total_budget), do: [total_budget]

  defp allocate_budgets(cycles, total_budget) do
    min_each = if length(cycles) * 2 <= total_budget, do: 2, else: 1
    weights = Enum.map(cycles, &max(&1.sample_count || 1, 1))
    total_weight = Enum.sum(weights)
    slack = max(total_budget - min_each * length(cycles), 0)

    Enum.map(weights, fn w ->
      min_each + div(slack * w, total_weight)
    end)
  end

  # Joins non-empty cycle point lists, inserting a `[break_ms, nil]` point
  # between consecutive cycles so ECharts breaks the line across idle gaps.
  defp join_with_cycle_breaks([]), do: {[], [], 0}

  defp join_with_cycle_breaks([first | rest]) do
    {ts_rev, val_rev, last_ms, count} = prepend_points(first, [], [], 0)

    {ts_rev, val_rev, _last_ms, count} =
      Enum.reduce(rest, {ts_rev, val_rev, last_ms, count}, fn points,
                                                              {t_acc, v_acc, prev_ms, n} ->
        [{next_ms, _} | _] = points
        break_ms = min(prev_ms + 1, next_ms)
        prepend_points(points, [break_ms | t_acc], [nil | v_acc], n)
      end)

    {Enum.reverse(ts_rev), Enum.reverse(val_rev), count}
  end

  defp prepend_points(points, ts_acc, val_acc, count) do
    Enum.reduce(points, {ts_acc, val_acc, nil, count}, fn {ms, val}, {t_acc, v_acc, _last, n} ->
      {[ms | t_acc], [val | v_acc], ms, n + 1}
    end)
  end

  defp compute_time_resolution(false, _timestamps, _count), do: {false, nil}
  defp compute_time_resolution(true, [], _count), do: {false, nil}

  defp compute_time_resolution(true, timestamps, count) do
    first_ms = hd(timestamps)
    last_ms = List.last(timestamps)
    span_ms = max(last_ms - first_ms, 1)
    buckets = max(div(count, 2), 1)
    {true, History.bucket_width(span_ms, buckets)}
  end

  # Uniform stride keeping the first and last row (matches PlotDB.XY.aligned/2).
  defp uniform_stride(rows, max_rows) do
    total = length(rows)

    if total <= max_rows do
      rows
    else
      step = ceil((total - 1) / (max_rows - 1))

      rows
      |> Enum.with_index()
      |> Enum.flat_map(fn {row, idx} ->
        if rem(idx, step) == 0 or idx == total - 1, do: [row], else: []
      end)
    end
  end

  defp ms_to_dt(nil), do: nil
  defp ms_to_dt(ms), do: ms |> trunc() |> DateTime.from_unix!(:millisecond)

  defp ms_to_end_dt(nil), do: nil
  defp ms_to_end_dt(ms), do: ms |> ms_to_dt() |> DateTime.add(999, :microsecond)

  defp us_to_dt(us), do: DateTime.from_unix!(us, :microsecond)

  defp fetch_time(%{"t" => t}), do: {:ok, t}
  defp fetch_time(_by_role), do: {:error, :no_time_channel}

  defp fetch_channels(by_role, roles) do
    channels = Enum.map(roles, &Map.get(by_role, &1))
    if Enum.all?(channels), do: {:ok, channels}, else: {:error, :not_aligned}
  end

  defp aligned(channels, full?, cut?) do
    one_dimensional? = Enum.all?(channels, &match?([_], &1.len))
    readable? = Enum.all?(channels, &is_binary(&1.samples))
    same_length? = cut? or match?([_], channels |> Enum.map(& &1.len) |> Enum.uniq())
    # thinned copies line up by index only when thinned with one stride
    same_stride? =
      full? or match?([_], channels |> Enum.map(& &1.thin_stride) |> Enum.uniq())

    if one_dimensional? and readable? and same_length? and same_stride?,
      do: :ok,
      else: {:error, :not_aligned}
  end

  # all channels thinned with one stride, so their first n values line up
  defp cut_at_shortest(numbers_by_role) do
    n = numbers_by_role |> Map.values() |> Enum.map(&length/1) |> Enum.min(fn -> 0 end)
    Map.new(numbers_by_role, fn {role, values} -> {role, Enum.take(values, n)} end)
  end

  defp numbers(channel, true), do: all_numbers(channel)

  # floats, as in a thinned copy
  defp numbers(%{thin_stride: 1} = channel, false),
    do: channel |> all_numbers() |> Enum.map(&(&1 && &1 * 1.0))

  defp numbers(channel, false), do: Decode.to_numbers("<f8", channel.samples)

  defp all_numbers(%{elementtype: type} = channel),
    do: Decode.to_numbers(type, Decode.decode(channel.encoding, type, channel.samples))
end
