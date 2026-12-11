# Proposal

## Why

Recorded SECoP acquisition data (`AcquisitionCycle`, `AcquisitionChannelChunk`, and `AcquisitionChannelData`) is currently stored in Postgres and listed on the session page, but no plot in `secant-service` can display it yet. Meanwhile, an `AcquisitionChannel`'s `value` parameter is often only a reduced summary (e.g. a mean or decimated scalar) of the actual high-rate acquisition buffer, so plotting only `value` hides the real signal. Issue #254 calls for making recorded and in-progress acquisition data a general, transparent data source across all full plots (both time-series and x–y plots, live and historical).

## What Changes

- **Transparent acquisition data layer (`SecantService.AcquisitionData`)**:
  - Read transparently from `acquisition_channel_data` for `:done` cycles and join/thin on the fly from `acquisition_channel_chunks` (cut at the shortest channel) for `:open` and `:pending` cycles, so plots do not depend on whether finalisation has finished.
  - Support both relative and absolute `t` channel timestamps by inferring relative offsets vs. Unix epoch seconds from the `t` values and anchoring relative offsets to the acquisition's start timestamp (`acquisition` ID when positive, else `cycle.started_at`).
  - Provide thinned time-window queries (single channel over `from_ms..to_ms` across cycles, with line breaks between cycles) and aligned multi-channel queries (`[t_us, x, y]` over cycles overlapping a segment or time window).
  - Resolve any `AcquisitionChannel` module (or its `value` parameter) to its `(sec_node_id, controller, role)` and fetch capability (`:incremental` vs. `:end_of_cycle`).
- **Capability-aware default source and Acquisition / Value toggle across plots**:
  - **Incremental channels (`_get_data_since`)**: default to **Acquisition** data in both live and historical views, with an **Acquisition / Value** toggle to switch to the reduced `value` parameter; fall back to `value` when no acquisition data exists yet.
  - **End-of-cycle channels (`get_data` / `_get_data` only)**: plot `value` during live views (since full samples are not available until a cycle finishes), and default to **Acquisition** data in historical views with an **Acquisition / Value** toggle (falling back to `value` when no acquisition data exists).
- **Time-series plots (`HistoryDB` — Live Dashboard, Data Browser, and System View `sv_plot`)**:
  - Plot acquisition samples over time with line breaks between cycles (never splicing reduced `value` readings into idle gaps between cycles).
  - Support pan/zoom window fetches, range buttons, and historical cursor following against acquisition cycles, plus live refresh on `Topics.acquisition_cycles(uuid)` updates for incremental channels.
- **X–Y plot widget (`XYPlot` / `sv_xy_plot` — Live and Historical System Views)**:
  - When `x` and `y` both resolve to `value` of recordable 1D `AcquisitionChannel` modules belonging to the same `AcquisitionController` (with a `t` channel), pair `x` and `y` by sample index from `AcquisitionData` rather than pairing polled `value` parameters, preserving `series`, `segment`, `window`, log-axis filtering, and thinning.
  - Subscribe to `Topics.acquisition_cycles(uuid)` in live views to update incremental x–y plots as chunks arrive and cycles finalise.
- **Out of scope**:
  - **Sparklines (`Sparkline` / `sv_sparkline`)**: stay on the `value` parameter so dashboard card grids remain lightweight and have no toggle chrome.
  - **Multi-dimensional (2D+ matrix) acquisition channels**: only one-dimensional numeric acquisition channels paired with a `t` channel are plotted in this change.
  - **Overlaying acquisition and `value` simultaneously on one chart**: users toggle cleanly between the two sources rather than mixing reduced and raw samples on one curve.
  - **Exporting acquisition data as CSV / NeXus**: unchanged in this change (existing CSV export stays on parameter readings).
  - **Custom `LinesPlot` / `ArrayPlot` role definitions** targeting non-`value` parameters or struct members: unchanged (acquisition data applies to `AcquisitionChannel` `value` plots and same-controller `sv_xy_plot` pairs).

## Capabilities

### New Capabilities
- `acquisition-data-plotting`: Transparent acquisition data querying across chunks and finalised channel data (with relative/absolute `t` timestamp inference), capability-aware default selection and Acquisition/Value toggling, and live/historical rendering in time-series (`HistoryDB`) and x–y (`XYPlot`) plots.

### Modified Capabilities
- `system-view-widgets`: `Plot widget` (`sv_plot`) uses acquisition data according to channel capability and offers the Acquisition/Value source toggle in live (incremental) and historical views.

## Impact

- **Backend data layer**: `SecantService.Acquisition`, `SecantService.AcquisitionData`, `SecantService.SecNodes` / `AcquisitionCycle` (cycle-range queries and optional supporting index), `SecantService.PlotDB`, `SecantService.PlotDB.Window`, `SecantService.PlotDB.XY`.
- **LiveView & components**: `SecantServiceWeb.Components.HistoryDB`, `SecantServiceWeb.Components.XYPlot`, `SecantServiceWeb.SystemView.Widgets`, `SecantServiceWeb.DashboardLive.Index`, `SecantServiceWeb.SystemsLive.Show`, `SecantServiceWeb.NodeBrowserLive.Index`.
- **Client JS hooks**: `assets/js/charts/echarts_chart.js` / `live.js` / `history_window.js` (cycle-break handling and live incremental refresh without losing zoom/pan) and `assets/js/charts/xy_chart.js` (refreshing acquisition data cleanly on updates).
- **Database**: No changes to existing hypertables (`readings`); at most a small composite index on `acquisition_cycles` for fast time-window lookups per controller.
