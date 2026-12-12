# Design

## Context

See [proposal.md](proposal.md) for motivation and scope.

Today, acquisition cycles are recorded into `acquisition_cycles`, `acquisition_channel_chunks` (while `:open` / `:pending` on incremental controllers), and `acquisition_channel_data` (once `AcquisitionRecorder.Finaliser` or `AcquisitionRecorder.EndOfCycle` marks the cycle `:done`). `SecantService.AcquisitionData.aligned_rows/3` already returns `[t_us, v1, ..., vn]` matching `SecantService.PlotDB.XY.aligned/2`, but:

1. It reads only a single `:done` cycle from `acquisition_channel_data`.
2. It assumes the `t` channel is always relative seconds added to `origin(cycle)`.
3. Neither `HistoryDB` (time-series plots on the live dashboard, data browser, and `sv_plot`) nor `XYPlot` (`sv_xy_plot`) queries `AcquisitionData` or listens to `Topics.acquisition_cycles/1`.

Meanwhile, `SecantService.Acquisition` already identifies recordable controllers, their channel roles, and whether a controller is incremental (`Acquisition.incremental?/1`).

## Goals / Non-Goals

**Goals:**
- Provide a single backend read path in `SecantService.AcquisitionData` that hides whether a cycle's samples live in `acquisition_channel_chunks` or `acquisition_channel_data`.
- Handle both relative and absolute Unix timestamps in the `t` channel without requiring node-side configuration.
- Integrate acquisition data cleanly into existing `HistoryDB` (time-series) and `XYPlot` (x–y) components without duplicating ECharts hooks, series colouring, or zoom/pan machinery.
- Keep query counts and memory/payload sizes strictly bounded on multi-week sessions with hundreds of cycles and multi-million-sample runs.

**Non-Goals:**
- Changing how `AcquisitionRecorder` or `AcquisitionRecorder.Finaliser` records or joins chunks.
- Feeding acquisition data into `Sparkline` / `sv_sparkline` (stays on `value`).
- Plotting 2D+ matrix acquisition channels or overlaying acquisition and `value` series simultaneously on one chart.
- Modifying `readings` TimescaleDB hypertables or continuous aggregates.

## Decisions

### 1. Channel-to-acquisition metadata resolution (`SecantService.Acquisition`)
Add `Acquisition.channel_source(module, modules)` (and `Acquisition.xy_source(x_module, y_module, modules)`) returning a lightweight map:
- Single channel: `%{sec_node_id, controller, role, mode: :incremental | :end_of_cycle, unit}` when `module` is a one-dimensional recordable `AcquisitionChannel` whose `AcquisitionController` also has a recordable 1D `"t"` channel; otherwise `nil`.
- X–Y pair: `%{sec_node_id, controller, x_role, y_role, mode}` when both `x` and `y` target the `"value"` parameter of 1D recordable channels under the **same** `AcquisitionController` (with a 1D `"t"` channel); otherwise `nil`.

**Rationale:** Keeping eligibility purely derived from the session's stored `modules` (already loaded in `DashboardLive.Index`, `NodeBrowserLive.Index`, and `SystemsLive.Show`) avoids any extra DB queries when deciding whether a plot supports acquisition mode or showing the toggle.

*Alternative considered:* Storing a denormalised flag on `Parameter`. Rejected because channel roles and incremental capability already live on the session's `Module`/`Command` records and never change within a session.

### 2. Transparent reads across chunks and `acquisition_channel_data`
Extend `SecantService.AcquisitionData` with a cycle-level loader `load_cycle_channels(cycle, roles, opts)` that both `aligned_rows/3`, `time_window/4`, and `xy_window/4` share:
- For `cycle.state == :done`: read `AcquisitionChannelData` (`:thin` unless `full: true`).
- For `cycle.state != :done`: read `AcquisitionChannelChunk` rows for `cycle.id` and `role in ["t" | roles]` (matching `cycle.acquisition` when present, else the minimum chunk `acquisition`), join each role with `Decode.join/1`, cut every role at `cut = Enum.min(lengths)` so channels stay aligned by index, and thin with a common stride if the sample count exceeds the requested budget.
- **Race-free finalisation handoff:** Because `AcquisitionRecorder.Finaliser` writes `acquisition_channel_data`, marks the cycle `:done`, and then deletes chunks, a reader that saw `state != :done` right before finalisation may observe empty chunks. When an unfinished cycle yields no chunks, `load_cycle_channels` re-checks `acquisition_channel_data` for that `cycle.id` before returning empty. That prevents any empty flash during the chunk → channel-data swap.

### 3. Inferring relative vs. absolute `t` channel timestamps
SECoP nodes may report `t` either as seconds since acquisition start (`0.0, 0.01, ...`, as nodebook does) or as absolute Unix epoch seconds (`1_700_000_100.0, ...`).

In `AcquisitionData`, determine timestamp mode per cycle from the first finite sample `t0` of the `"t"` channel:
- Define `@absolute_epoch_threshold 946_684_800.0` (2000-01-01T00:00:00Z).
- If `t0 >= @absolute_epoch_threshold`: treat every finite sample `t` in that cycle as absolute Unix seconds (`round(t * 1_000_000)` µs).
- Otherwise: treat every finite sample `t` as relative seconds from `origin_us(cycle)` (`origin_us + round(t * 1_000_000)`), where `origin_us` uses `round(cycle.acquisition * 1_000_000)` when `cycle.acquisition > 0` and `DateTime.to_unix(cycle.started_at, :microsecond)` otherwise.
- Non-finite `t` samples (`:nan` / `nil`) are dropped.

**Rationale:** Even a year-long continuous acquisition has relative timestamps of `~3.15e7` s, nearly two orders of magnitude below `9.47e8`, while any modern Unix clock timestamp is `~1.7e9`+. Evaluating once per cycle from the first finite sample is O(1), deterministic, and works identically for chunks and finalised data.

*Alternative considered:* Comparing `abs(t0 - origin_s) < abs(t0)` (proximity to `origin_s`). Equivalent for modern dates, and slightly trickier if a node clock was ever unsynchronised (e.g. 1970 epoch); using a clean threshold (`>= 2000-01-01`) with a proximity sanity check (`abs(t0 - origin_s) < 10 years` or `origin_s < threshold`) handles both cleanly and predictably.

### 4. Multi-cycle time-window and x–y queries, thinning, and cycle breaks
Add two window functions on `SecantService.AcquisitionData`:
- `time_window(source, from_ms, to_ms, opts)` (for `HistoryDB`):
  - Finds cycles of `(sec_node_id, controller)` overlapping `[from_ms, to_ms]` (`started_at <= to` and `(ended_at IS NULL OR ended_at >= from)`), ordered `started_at ASC, inserted_at ASC`.
  - Allocates a point budget (`@time_budget 4_000`, matching `PlotDB.History`) across the overlapping cycles proportional to each cycle's `sample_count` (with a minimum floor of 2 points per cycle so short runs stay visible).
  - Loads `:done` cycles in batches (e.g. 20 cycles per batch) reading `:thin` only — except when a single `:done` cycle is zoomed into a narrow sub-range where `thin_stride > 1` and the visible slice needs finer detail, in which case it reads `:data` for that one cycle.
  - Thins each cycle's filtered points to its budget using `SecantService.PlotDB.Thinning.minmax/2` (preserving peaks/spikes, consistent with `PlotDB.History`).
  - Inserts a `[last_ms + 1, nil]` break point between consecutive cycles so ECharts breaks the line across idle intervals without splicing `value` readings.
  - Returns `%{values, timestamps, aggregated, bucket_ms, resolution_label}` compatible with `PlotDB.TimePlot` / `PlotDB.Window`.
- `xy_window(source, from_us, to_us, opts)` (for `XYPlot`):
  - Finds cycles overlapping `(from_us, to_us]`, reads `["t", y_role, x_role]` transparently across chunks and finalised data, filters to `(from_us, to_us]` and `positive` log-axis constraints, and thins to `opts[:max]` (`20_000` historical, `10_000` live) using uniform stride keeping the first and last point of each cycle (matching `PlotDB.XY.aligned/2`).
  - Returns `[t_us, y, x]` rows directly consumable by `XYPlot.with_series/4` and `XYChart`.

### 5. Query count and payload size on long recordings
Expected database cost and browser payload on representative long recordings:

| Scenario | Postgres queries | Server DB read | Browser payload |
| --- | --- | --- | --- |
| Full overview of 7-day session (200 completed cycles × 100k samples = 20M samples) in `HistoryDB` | **1** cycle-header query + **10** batched `:thin` reads (20 cycles/batch, 2 roles each) = **11 queries** (1 query per batch avoids peak memory spike; ≤ 20 cycles uses **2 queries** total) | Batches of ≤ 6.4 MB thinned floats, discarded immediately after thinning each batch | ≤ **4,000** `[ms, val]` points (**~100 KB** JSON) |
| Zoomed 10 s window inside a single 1M-sample completed cycle in `HistoryDB` | **2 queries** (cycle header + `:data` for `"t"` and role) | Single cycle's uncompressed `STORAGE EXTERNAL` channel binaries (or `thin` if stride suffices) | ≤ **4,000** points (**~100 KB** JSON) |
| Live incremental update on 1 running cycle in `HistoryDB` | **2 queries** (cycle header + chunks for `"t"` and role) | Active cycle's chunks (thinned server-side before push) | ≤ **4,000** points (**~100 KB** JSON) |
| Historical `XYPlot` over a segment (1–5 cycles) or 1 h window | **2–3 queries** (1 cycle-header + 1 batch `:thin` + optional 1 chunk query if an open cycle overlaps) + existing `segment`/`series` queries (2–3) | Thinned channel copies only (`≤ 20k` samples/cycle) | ≤ **20,000** points (**~500 KB** JSON; ≤ 10,000 / ~250 KB live) |

### 6. Capability-aware default, fallback, and toggle UX
- **Eligibility matrix:**
  - Incremental + Live: toggle shown, default `:acquisition` (auto-falls back to `:value` if `not AcquisitionData.has_data?/1`; auto-switches to `:acquisition` when the first cycle arrives unless the user explicitly chose `:value`).
  - Incremental + Historical: toggle shown, default `:acquisition` (falls back to `:value` if no acquisition data exists).
  - End-of-cycle + Live: no toggle shown, always `:value`.
  - End-of-cycle + Historical: toggle shown, default `:acquisition` (falls back to `:value` if no acquisition data exists).
- **`HistoryDB` UI:** Add a compact segmented `Acquisition | Value` toggle in the existing toolbar (`lib/secant_service_web/components/historyDB.ex`), using the same styling as the Graph/Table tabs. In Acquisition mode, hide the envelope toggle (continuous aggregates apply only to `readings`) and omit recording-gap overlays (cycle breaks already delineate idle time).
- **`XYPlot` UI:** Add a compact `Acquisition | Value` toggle button group in the top-right corner of the plot container when eligible. Switching reloads via `start_async(:load, ...)` and clears queued parameter reports when in Acquisition mode.

### 7. Live update plumbing (`Topics.acquisition_cycles/1`)
- `DashboardLive.Index` and `SystemsLive.Show` subscribe to `Topics.acquisition_cycles(node.uuid)` when attached to a live node (matching `NodeBrowserLive.Index`).
- On `{:acquisition_cycle, uuid, _cycle_id}`:
  - Forward `acquisition_update: cycle_id` via `send_update` to `HistoryDB` (only when the selected/rendered module is an incremental acquisition channel) and to `XYPlot` (only for registered acquisition-capable x–y plots).
  - Inside `HistoryDB` and `XYPlot`, coalesce updates while an async load is already in flight (`reload_pending?: true`), running at most one refresh after the current load completes — matching the existing back-pressure pattern in `XYPlot` and `Sparkline`.
  - Refresh pushes preserve zoom/pan/legend state (`keep: true` in `XYPlot`; a dedicated live-replace event in `EChartsChart` that updates series data without resetting `dataZoom`).

## Database Migrations

- **One small index migration** on `acquisition_cycles` (not a hypertable):
  - Add composite index `[:sec_node_id, :controller, :started_at]` on `acquisition_cycles` so per-controller time-window queries scan only that controller's cycles in time order.
- **Effect on existing hypertable data:** **None.** The `readings` hypertables, compressed chunks, and continuous aggregates are completely untouched. Existing `acquisition_cycles` and `acquisition_channel_data` rows require no backfill.

## Risks / Trade-offs

- **[Risk] Large active cycle with tens of thousands of chunk rows polled every 2 s** → **Mitigation:** Coalesce PubSub updates while a load is running, keep live polling interval at 2 s, and avoid reading chunk binaries on non-visible plots (only mounted live plots in Acquisition mode subscribe/refresh). If multi-hour live runs show noticeable chunk-join cost on every 2 s refresh, a follow-up can cache the joined prefix per component and fetch only chunks with `start >= last_index`.
- **[Risk] Many cycles (e.g. 500+) in a multi-week full overview loading `:thin` blobs** → **Mitigation:** Process `:done` cycles in bounded batches (20 cycles at a time), thinning each batch immediately to its proportional point share and discarding raw binaries before reading the next batch so BEAM memory stays flat.
- **[Risk] Ambiguous `t` channel from a node with an unsynchronised 1970 clock** → **Mitigation:** Combine the epoch threshold (`>= 2000-01-01`) with a fallback check: if `cycle.started_at` itself is before 2000 (not possible on real servers since `started_at` comes from node/server UTC), treat `t` as relative. Document the heuristic clearly in `AcquisitionData`.
- **[Risk] Switching live `HistoryDB` between Acquisition and Value loses in-memory live parameter buffer** → **Mitigation:** Switching sources triggers a clean full reload of the active time window from Postgres (plus `NodeDBWriter.pending/2` for `XYPlot`), matching how `HistoryDB` already reloads on display-mode changes.
