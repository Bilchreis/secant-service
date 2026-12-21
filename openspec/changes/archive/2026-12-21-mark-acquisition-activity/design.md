# Design

## Context

- **Status readings.** A controller's `status` is stored in `readings` like any parameter: one row per update, as `value_json = {"value": [code, text]}`. A value containing a NUL character is stored as `{"type", "json"}` instead (`reading/storage.ex:153`). The only index is `(parameter_id, timestamp)`.
  - `NodeDbWriter` stores every update that has a new timestamp. Whether the node re-sends an unchanged status on each poll or only on change is up to the node, so either case must work. On one end, a status sent only on change leaves a single row for a whole 4-hour acquisition. On the other, re-sending every second leaves 2.6 M rows over 30 days.
  - `NodeDbWriter` buffers up to 10 s before it writes.
- **Status aggregates.** `reading_member_states_1m` and `_1h` (`PlotDB.Aggregates.states/4`, which takes the `%Parameter{}`) hold `first_at`, `last_at` and `count` per bucket and per status code, but only for buckets that have readings. `PlotDB.History` reads views for the middle of a window and raw readings for its head and tail, and snaps bucket widths with `bucket_width/2`.
- **Cycle rules.**
  - The predicates are `AcquisitionRecorder.Common.busy?`, `preparing?` and `prepared?`, applied by the end-of-cycle rules in `end_of_cycle.ex:395-429`.
  - Cycle rows only exist for controllers with recordable channels (`Acquisition.recordable_controllers`). They have no holds.
  - Incremental cycles start at the acquisition id's time.
- **Modules and plots.**
  - `Acquisition.controller_of/2` stops at the first controller that lists a module.
  - `acquisition_source` exists only for 1-D recordable channels with a `t` channel, and only when there is no plot spec. That excludes the MassSpec role (`test/support/systems/mass_spec.ex`), whose `%ArrayPlot{}` still plots `value` as a heatmap with labels.
- **Live paths.**
  - `{:value_updates, …}` from `NodeValues` drops an update whose value didn't change (`node_values.ex:271`), and keeps one entry per parameter per 250 ms.
  - `{:plot_data, batch}` from `PlotCache` keeps every report, in order. `PlotCache` flushes it before broadcasting `{:recording, …}` (`plot_cache.ex:99-103`). `DashboardLive` and `SystemsLive` already receive both.
- **The hook.**
  - `_composeOption` sets the tooltip class and the heatmap's `scopeVisualMap` only when `_gapsOn` (`echarts_chart.js:502`).
  - `HistoryWindow._fetchWindow` fetches a window only when the plot's own overview is thinned (`history_window.js:88-93`).
  - `markArea` ignores `itemStyle.decal` (`echarts/lib/model/mixin/itemStyle.js`).
  - The grid top varies by plot: 44, 28 or 12 px (`arrays.js:172`).
  - The recording-gap machinery is the model: `_gaps` and `gaps`, `gap-chart-<id>`, `regionSeries`/`regionPatches`, and `readout.js`.

## Goals / Non-Goals

**Goals:**
- One server-side state machine, shared by loads, replies and live updates, next to the recorder's predicates.
- A bounded cost on long recordings whether the node sends its status on every poll or only on change.
- True start and end times in the readout, even for intervals cut by a window's edges.

**Non-Goals:**
- Changing the recorder or the cycle rows.
- Telling held from acquiring inside a run at coarse zoom.
- Extending a time axis to show an ongoing acquisition: a history plot and the live "All" range end at the data, as with recording gaps.

## Decisions

### 1. States come from status readings, by a server-side state machine

`PlotDB.Activity.step/2` and `intervals/2` are pure. They use the `Common` predicates, moved to a shared module if that is cleaner, and keep the recorder's tests green.
- `idle` → `acq`: on BUSY that is not Preparing;
- `acq` → `held`: on a Prepared code;
- `held` → `acq`: on BUSY;
- Preparing inside `acq` stays `acq`;
- `acq`/`held` → `idle`: on anything else.

The output is time-ordered entries that tile the known time: `[t0, t1 | nil, "acq" | "held" | "idle" | "run", extra]`.
- **`extra` of an ended `acq` or `held`:** `[end_code, end_text]` when the end code is not 1xx IDLE.
- **`extra` of a run:** `[count, total_ms]`, or `nil` when they are unknown.
- **`t1` is nil** only when the state lasts to the end of the recorded data, with no later reading and no gap. A state cut by a window's right edge gets its true end (Decision 3).
- **Unparsable codes** don't change the state: the query guards the cast with `jsonb_typeof(value_json->'value'->0) = 'number'`, so NUL-escaped or malformed rows are skipped.
- **Incremental controllers:** a `BUSY → PREPARING → PREPARED` sequence after the node reports completion ends the recorder's cycle (`incremental.ex:496`), but it is `held` here until the status leaves Prepared. The strip follows the status. See Risks.

*Rejected:*
- **Cycle rows.** They have no holds, exist only for recordable controllers, and incremental ones can start late or be missing.
- **A table of activity transitions written by the recorder.** It needs a migration, covers no older sessions, and couples plots to the recorder.
- **Stepping the state in the hook.** That would be a second copy of the rules.

### 2. Two read paths, chosen by window length

The server sends at most about 1000 entries per load. Entries closer together than `res = window / 1000` are merged into runs on the server, and the hook merges further at the drawn minimum width (Decision 5). A historical first load has `from = nil`, which resolves to `Builders.plot_start_ms/1`, so a stale status from before the session can't widen the window.

**Raw path (window ≤ 12 h):**
- One query over the status readings in `[from, to]`, ordered by `(timestamp, id)`. It keeps a row when its class (busy, preparing, prepared, other) differs from the previous row's, or when it is the first reading after a recording gap. The gap ends come in as parameters, so `lag()` can't swallow a resume.
- At most 43 k index-ordered rows at 1 s polling. Only transitions are returned.

**Aggregate path (window > 12 h):**
- `Aggregates.states/4` reads member 0 of the status parameter. The bucket is snapped like `History.bucket_width/2` to a round width of at least `res`, so whole hours read the hourly view.
- Each bucket's state is the code with the greatest `last_at`. The state is carried forward through empty buckets from the state at `from` (Decision 3) until another bucket or a recording gap changes it. A long acquisition whose status was sent only at its start and end therefore stays a run across the empty hours.
- A bucket that holds both a busy code and a non-busy code, or whose carried state is acquiring, is part of a run, and neighbouring run buckets join.
- The head, the tail after `materialized_until`, and a parameter whose status member isn't an enum (`{:error, :not_aggregated}`) use the raw path, with server merging at `res`.
- **Run count and total:** on the raw path they come from the transitions it merged. On the aggregate path they come from one `controller_cycles_in_window` query when the controller has recordable channels; without cycle rows the run's `extra` is `nil` and the readout leaves them out.

*Rejected:*
- **The raw path only.** 2.6 M rows per 30-day load.
- **Aggregates only.** A 1-minute floor can't place a 4-second single shot.

### 3. Window edges and unknown time

**The state at `from`, and the true start of the entry that covers it.**
- One query reads the last reading before `from`, never past the latest gap end at or before `from`. A gap in between means the state at `from` is unknown.
- When that reading is Prepared or Preparing, the search continues back, within the same gap bound, to the last reading in neither class. That tells a hold inside an acquisition from an idle `prepare`.
- To find the entry's true start, the search goes back to the last reading of a different class, again bounded by the gap. To keep this cheap at 1 s polling:
  - it first looks in `reading_member_states_1h` for the latest hour before `from` that has a different class;
  - it then reads that hour raw;
  - before `materialized_until` is reached, it reads raw back to it.

  That is at most an hour of rows plus the unmaterialized tail.

**The true end of the entry that covers `to`:** the same search forward, from `to`. If there is no later reading of a different class and no gap, the entry is ongoing (`t1` nil).

**Unknown time.** Recording gaps cut entries: an entry ends at a gap's start and has no end status, and nothing is emitted until the first status reading after the gap. The gaps come from `Gaps.for_param(status_param_id, …)`; a plot whose option already has `_gaps` passes them in. Nothing is emitted before the session's first status reading.

### 4. Where it plugs in

**Activity source.**
- `Acquisition.controllers_of/2` collects every controller listing a module.
- `Acquisition.activity_source(module, modules)` returns `%{sec_node_id, controller, status_parameter}` (the `%Parameter{}`) when exactly one controller lists the module. The module must not be the controller itself, and the controller must have a `status` parameter.
- Unlike `acquisition_source`, it doesn't depend on the plot spec. `module_detail` and `SystemView.Context`/`sv_plot` (`activity_sources`) set it for module plots, custom role plots included, and for `value` plotted on its own. `HistoryDB` takes it as a new attr.

**Loads.**
- `HistoryDB` pipes the result of `init_plot` (`PlotDB.init/…` or `PlotDB.init_acquisition/…`, gaps already put) through `Activity.put(plot, source, Activity.load_window(mode))`, which sets `option._activity = %{entries: […], aggregated: bool, controller: name}`. `PlotDB` and `Window` stay unaware of the strip.
- A failure in `Activity.put` or `Activity.reply` is logged and leaves the plot or reply without the strip; it never fails the load.
- `Activity.put` covers number lines (including `LinesPlot`), heatmaps and Lines mode (including `ArrayPlot`), and acquisition plots. It returns other plots unchanged.
- On `:live` loads, the controller's status readings still in `NodeDbWriter.pending/2` are merged in first, as `XYPlot` does (`xy_plot.ex:370`), so a plot opened right after `go` sees the BUSY reading.

**Replies.**
- `HistoryDB` merges `Activity.reply(plot, source, {from, to})` as `activity: %{entries, aggregated, from, to}` (`from`/`to`: the window it covers, nil for the plot's start or now) into the map results of `Window.fetch_range`, `fetch_window`, `fetch_overview` (`{nil, nil}`: the whole session) and `fetch_acquisition_replace/3` (from the live range start to now), inside the same async task. A `{:rebuild, …}` result is left alone: the rebuilt load carries it.
- The hook keeps one list of entries and splices each reply's entries over its `[from, to]` (`mergeActivity`), so detail fetched on a zoom stays; and the time ranges its raw (not aggregated) replies cover.
- Because `_fetchWindow` returns early when the series data is raw, the hook sends `fetch-activity-window` on zoom or pan whenever the shown activity is `aggregated`, even when the series data needs no fetch. `HistoryDB` answers it with `Activity.reply` alone.

**Live.**
- `HistoryDB` keeps `:activity_state` (the state, the open entry's start, and whether it is unknown), seeded from the load's last entry.
- `DashboardLive` and `SystemsLive` forward the controller's `status` reports from `{:plot_data, batch}`, which keeps every report in order, to `send_update(HistoryDB, activity_status: reports)`, the reports as sent (`[[code, text], qualifiers]`); `HistoryDB` reads each one's time from its `t` qualifier.
- `HistoryDB` steps them and pushes `activity-chart-<id>` `{ms, state, extra}` only on a change. That includes leaving "unknown", which happens on the first report after a reconnect even when the status didn't change.
- `{:recording, :stopped, …}` closes the open entry at that time and makes the state unknown. This is handled whenever the option has `_activity`, independently of `_gaps`, because acquisition plots have no `_gaps`. `PlotCache` flushes before it broadcasts that event, so no earlier status can reopen the entry.
- Events during a load are queued, as `gap_events` are.

### 5. The strip: marks on a helper series, sized in pixels

**`assets/js/charts/activity.mjs`** holds pure functions with node tests:
- `mergeActivity(overview, detail, events)`;
- `stripMarks(entries, pxPerMs, minPx)`: widens `acq`/`held`/`run` entries to `minPx` (3 px), joins those less than `minPx` apart into runs (adding up their counts and totals, or `nil` if any is unknown), and drops `idle`;
- `activityAt(t, entries)`: a binary search that includes the idle entries;
- `activityText(entry, now, fmt)`: the readout lines from the spec.

**Drawing.**
- `_composeOption` appends a silent, unnamed helper series, `id: "activity-strip"`, per time axis, like `regionSeries`.
- Each mark is a `markArea` item `[{xAxis: t0, y: top}, {xAxis: t1, y: top + 4}]`. `top` is the grid's real top, `getComponent("grid", i).coordinateSystem.getRect().y`, because the composed `grid.top` differs by plot mode.
- An open entry ends at `Infinity`, clamped to the right edge. The review checked that mixed coordinates, clipping and unfiltered marks behave this way in the bundled `MarkAreaView`; task 4.1 confirms it in a render.
- `acq` and `run` marks use `--sc-st-busy-fill`, the status colour of BUSY in both themes, at 0.85 opacity. `held` uses a diagonal-hatch canvas pattern in the same colour, cached per theme, as `itemStyle.color` (`{image, repeat: "repeat"}`), because `markArea` ignores `decal`.
- `markArea.z` sits above the data. Emphasis and blur styles equal the normal ones, as for the gap regions.

**Patching.** The marks depend on the pixel scale, so they are recomputed:
- on each series patch, on both patch paths;
- on `datazoom` and `restore`, whether or not a window fetch follows;
- on a live flush that moves the axis;
- in the chart's `ResizeObserver` callback, after `resize()`.

**Tooltip and readout.**
- `_composeOption` sets the `sc-chart-tooltip` class and `scopeVisualMap` when `_gapsOn || _activityOn`, so hiding the tooltip works on acquisition plots too.
- `_showReadout` checks the strip first: within ±3 px of it, `activityAt` and `activityText` fill the readout `<div>`, and `gap-hover` is set. After that it falls back to the heatmap cell, then the gap regions, as today.

*Rejected:*
- **Full-height idle shading.** See the proposal.
- **A custom series.** `filterMode: "filter"` drops items whose ends both lie outside the window.
- **`graphic` elements.** They need their own zoom and resize handling and don't clip to the grid.

## Risks / Trade-offs

- **Aggregate runs are bucket-aligned:** at a 30-day zoom a run's edges are off by up to one bucket, which is under one mark width. → Zooming in fetches raw activity (`fetch-activity-window`).
- **Run counts need cycle rows** on the aggregate path, and miss short incremental runs. → The readout omits them when unknown. Single entries always come from status.
- **Incremental completion through Prepared:** the strip shows `held` where the recorder has already ended the cycle. → It follows the status the user saw, and the readout says "Held".
- **Edge searches** cost up to an hour of raw rows plus the unmaterialized tail, twice per load. → They are bounded, and they are skipped when the window starts at the plot start or ends at the data end.
- **A status flapping on every poll** gives many entries. → They are merged at `res` on the server and at 3 px in the hook.
- **A number line touching the top of the grid** passes under the 4 px strip. → The strip is thin and semi-transparent. Task 4.4 checks it.

## Query count and payload

| Load | Queries added |
| --- | --- |
| Raw path (≤ 12 h) | transitions 1, state at `from` 1–2, edge searches 0–4, gaps 0–1 (acquisition plots) |
| Aggregate path (> 12 h) | aggregates 1, raw head and tail 1–2, state at `from` 1–2, edge searches 0–4, cycles 0–1, gaps 0–1 |

All of these are indexed and bounded as described above, so the worst case is about a dozen small queries per load. A live load adds one `NodeDbWriter.pending` call, which is in memory.

- **Payload:** about 35 B per entry, so at most about 1000 entries (under 40 kB) per load. A day of single shots every 10 minutes is about 290 entries (10 kB). A few long acquisitions come to well under 1 kB.
- **Live:** one push per state change.

## Migration Plan

No database migration; hypertable data and the continuous aggregates are untouched. Deploy with the app, roll back by reverting. Plots without an activity source are unchanged.
