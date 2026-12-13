# Tasks

## 1. Server: activity source

- [x] 1.1 In `SecantService.Acquisition`:
  - add `controllers_of/2`, which returns every controller listing a module (`controller_of/2` keeps its behaviour);
  - add `activity_source/2`, which returns `%{sec_node_id, controller, status_parameter}` when exactly one controller lists the module, the module is not that controller, and the controller has a `status` parameter, and nil otherwise.

  Extend `test/secant_service/acquisition_test.exs`:
  - a channel without `get_data` gets a source;
  - an array (spectrum) channel gets one;
  - the controller itself gets none, even if it lists itself;
  - a channel listed by two controllers gets none;
  - an unlisted module gets none;
  - a controller without `status` gives none.

  Verify the file passes.

## 2. Server: deriving entries

- [x] 2.1 Create `SecantService.PlotDB.Activity` with the pure `step/2` and `intervals/2` (design.md Decisions 1 and 3), reusing the `AcquisitionRecorder.Common` status predicates. Move them into a shared module if both need them, and keep the recorder's tests green.

  Write `test/secant_service/plot_db/activity_test.exs` covering:
  - every "Activity states" scenario, including a hold ending in ERROR and an unreadable code;
  - an entry cut by a gap (no end status, unknown until the next reading);
  - nothing before the first reading;
  - `t1` nil only at the end of the data;
  - merging into runs at a resolution, with counts and totals, and `nil` when unknown.

  Verify it passes.
- [x] 2.2 Add the raw path (Decisions 2 and 3):
  - the transitions query, with the code cast guarded, ordered by `(timestamp, id)`, and forced rows after gap ends;
  - the state at `from`, bounded by the latest gap end, with the search back over Prepared/Preparing;
  - the true start and end searches through the hourly states view, raw within that hour, and raw over the unmaterialized tail;
  - gap clipping;
  - `from = nil` resolved with `Builders.plot_start_ms/1`.

  Add DB tests that insert status readings, covering:
  - a window starting mid-acquisition with no reading inside it;
  - a window in a hold that began before it;
  - BUSY → gap → PREPARED before the window gives unknown, not held;
  - `IDLE → gap → IDLE` resumes after the gap;
  - unchanged rows at 1 s collapse to transitions;
  - a zoomed window inside a finished 1-hour acquisition reports its true start and end and is not ongoing;
  - a NUL-escaped or malformed status row is skipped.

  Verify they pass.
- [x] 2.3 Add the aggregate path for windows over 12 h:
  - `Aggregates.states/4` on the status parameter, with the bucket snapped like `History.bucket_width/2`;
  - each bucket's state by its latest `last_at`, carried through empty buckets;
  - raw head, tail and a non-enum fallback;
  - run counts and totals from `controller_cycles_in_window` only when the controller has recordable channels.

  Refresh the continuous aggregate in the test the way `aggregates_test.exs` does, and verify:
  - a 3-day window of single shots gives runs with the cycle counts;
  - a 4-hour acquisition sent only on change is one run across its empty buckets;
  - the tail after `materialized_until` is covered;
  - a 30-day window uses the hourly view and returns at most ~1000 entries;
  - a controller without cycle rows gives runs with `nil` counts.
- [x] 2.4 Add `Activity.put/3` (`option._activity = %{entries, aggregated, controller}`) and `Activity.reply/3` (`%{activity: …}`), covering number lines, `LinesPlot`, heatmaps, Lines mode, `ArrayPlot` and acquisition plots, and skipping the rest. On `:live` loads, merge the controller's status from `NodeDbWriter.pending/2`. Document the payload in the moduledoc. Unit tests:
  - a number line, an `ArrayPlot` heatmap and an acquisition plot get `_activity`;
  - Enum, Struct and ArrayLatest plots don't;
  - a reply without a source is `%{}`;
  - a live load sees a BUSY reading that is still pending.

## 3. Server: wiring loads, replies and live updates

- [x] 3.1 Pass `activity_source`:
  - from `module_detail` and from `SystemView.Context`/`sv_plot` (`activity_sources`), independent of the plot spec, into `HistoryDB`;
  - in `HistoryDB`, onto the loads of `PlotDB.init`/`PlotDB.init_acquisition` and the replies of every `Window.fetch_*` and `fetch_acquisition_replace/3` (design.md, Loads and Replies);
  - add the `fetch-activity-window` event answered with `Activity.reply` alone;
  - keep `strip_payload/1` from storing the entries.

  Tests:
  - in `dashboard_live_test.exs` and `node_browser_live_test.exs`: the first load, a window reply and an overview reply of a channel plot carry the activity; a non-channel plot carries none; `fetch-activity-window` replies;
  - in `acquisition_system_view_live_test.exs` and `system_history_live_test.exs`: the MassSpec role's `ArrayPlot` and a channel role carry it.

  Verify they pass.
- [x] 3.2 Live:
  - forward the controller's `status` reports from `{:plot_data, batch}` in `DashboardLive` and `SystemsLive` as `send_update(HistoryDB, activity_status: …)`;
  - step `:activity_state` in `HistoryDB` and push `activity-chart-<id>` only on a change, including leaving "unknown";
  - handle `{:recording, :stopped, …}` whenever the option has `_activity`, independent of `_gaps`;
  - queue events during a load, like `gap_events`.

  Tests in `dashboard_live_test.exs`, plus one in a system view test:
  - IDLE→BUSY pushes one change;
  - repeated BUSY pushes nothing;
  - a disconnect closes the entry on a Value plot and on an Acquisition-mode plot;
  - a reconnect with unchanged BUSY pushes acquiring again;
  - an event during a load is delivered after it.

  Verify they pass. Update the `HistoryDB` and `PlotCache` docs on who consumes `plot_data`.

## 4. Chart hook: the strip

- [x] 4.1 In a render test on the bundled ECharts, confirm what the review found in `MarkAreaView`:
  - a `markArea` item mixing `xAxis` with pixel `y` draws a 4 px band at the grid's top;
  - it is clipped to the grid and not filtered by `filterMode: "filter"`;
  - an `Infinity` end clamps to the right edge;
  - a canvas-pattern `itemStyle.color` renders the hatch.

  If anything fails, switch to a hidden `[0, 1]` y-axis and note it in design.md Decision 5. Record the result in the PR.

  Result (ECharts 6.1.0, server-side SVG render of a 600×300 chart, plot area x 50–550, y 40–260): all four hold. `[{xAxis: t0, y: 40}, {xAxis: t1, y: 44}]` draws x 100–150, y 40–44; areas reaching past either end of the axis are cut at x 50 and x 550; an area spanning a `filterMode: "filter"` zoom window stays, edge to edge; `xAxis: Infinity` ends at x 550; a pattern `itemStyle.color` fills the area with a pattern. The clipping is in the area's geometry (`MarkAreaView`), so the canvas renderer gets the same.
- [x] 4.2 Create `assets/js/charts/activity.mjs` with `mergeActivity`, `stripMarks`, `activityAt` and `activityText` (Decision 5), and `activity.test.mjs` covering:
  - a 4 s entry at a 1-day zoom widened to 3 px;
  - 144 single shots a day kept separate;
  - a 30-day zoom joined into runs with summed counts and totals, `nil` staying `nil`;
  - detail spliced over the overview;
  - live events opening and closing an entry, and leaving "unknown";
  - the text for acquiring, held, idle, an ERROR end of an acquisition and of a hold, ongoing, and a run with and without counts.

  Verify with `node --test assets/js/charts/`.
- [x] 4.3 Wire it into the hook:
  - read `_activity` in `echarts_chart.js`;
  - add the tooltip class and `scopeVisualMap` when `_gapsOn || _activityOn`;
  - append the strip helper series per time axis, with the grid's real top;
  - recompute patches on both patch paths, on `datazoom`/`restore`, on live axis moves and on resize;
  - splice every reply's activity into one list, keep the ranges covered raw, and send `fetch-activity-window` when the shown activity is aggregated;
  - add the replies' `activity` in `live.js`/`history_window.js`, `replace-chart-data` included;
  - listen for `activity-chart-<id>`;
  - check the strip first in `readout.js` `_showReadout` (±3 px);
  - colour with `--sc-st-busy-fill` and a cached hatch pattern per theme.

  Verify `node --test assets/js/charts/*.test.mjs` and `mix assets.build` pass.
- [ ] 4.4 Check in the browser against the dev server, using the `run-app` skill and a sim node with an AcquisitionController in single-shot and continuous runs:
  - ticks at a day's zoom;
  - runs at a coarse zoom, which separate on zooming in;
  - a hold shown hatched;
  - the strip next to a recording-gap region;
  - the hover texts, with the usual tooltip below the strip and no double tooltip in Acquisition mode;
  - a live `go` filling to the right edge and closing at IDLE;
  - a resized inspector;
  - the dark theme;
  - the MassSpec heatmap;
  - a number line at the top of its range staying readable under the strip.

  Checked on 2026-12-12/13 against `sim_potentiostat` (controller `queue`), driven over SECoP: go, hold, go, stop, three single shots, and three pauses of live updates during an acquisition. Seen as specified: the live strip filling to the right edge and closing at IDLE; a hold hatched; separate shots at 10 min and a run ("4 acquisitions … 1.4 min acquiring") at 1 h and 1 d; the hover texts, with the axis tooltip hidden over the strip and back below it; the strip beside gap regions (Value mode), neither hiding the other; the light and dark themes; a narrower plot; lines near the top of the range readable.

  Found and fixed: after a pause of live updates the node sends its unchanged status again with the time it last changed, from before the gap, and the live strip drew the acquisition across the gap. A status from before the last stop now holds from when it came.

  Not checked: the MassSpec heatmap (no mass spectrometer with a controller among the sim nodes; covered by `node_browser_live_test.exs`). Open: after a pause, a reloaded plot shows nothing from the resume to the next status change, because the status sent again on reconnect is not stored in the new recording span.
## 5. Finish

- [x] 5.1 Run `mix precommit` and fix anything it reports.

  Compile, format, `credo --strict`, `ash.codegen --check` and dialyzer pass; 976 of 977 tests pass. The one failure is `DashboardLiveTest`'s `render_async` 100 ms timeout, which hits 1–2 different tests per run on `main` as well (checked on 66b0976).
