# Proposal

## Why

The historical system view's timeline always spans the whole session, so on a long experiment one pixel stands for minutes and an arrow key for hours. A region of interest can't be scrubbed through at a useful resolution. On a 3-week session a ~2500 px track is about 12 minutes per pixel, and an arrow key moves 2.5 hours. The data browser's history view has no session-wide way to pick a stretch of time at all. Its plot zooms by wheel and box, and its hidden ⇄ range slider has the same coarseness, shows no recording gaps and takes no typed dates.

## What Changes

- **A session interval:** a start and an end inside the session that say which part of it to look at. With none chosen, the interval is the whole session, as today.
- **A session bar for picking it, on both views.** It has:
  - an overview of the whole session, with the recording gaps hatched and a brush over the interval: drag the brush to move it, drag its edges to resize it, or click outside it to centre it there;
  - a date+time picker for the start and one for the end (the browser's own date+time input, to the second), limited to the session;
  - presets: 10 min, 1 h, 6 h, 1 d and "all". Presets longer than the session are not offered.
- **System view: the timeline zooms to the interval.** The existing track becomes the detail track and spans only the interval. Clicking, dragging and keyboard steps work within the interval, so their resolution follows its width. The cursor always lies inside the interval: moving the interval past the cursor brings the cursor with it. Playback that runs past the interval's end moves the interval forward to the cursor, keeping its width. Plots keep their 20-minute window centred on the cursor: the interval doesn't change them.
- **History view: the interval is the plot's window, both ways.** Picking an interval zooms the module plot to it. Zooming, panning or resetting the plot moves the brush and the picker values along. On this page the bar takes over from the ⇄ ECharts range slider, which is no longer offered there. The dashboard keeps it.
- **The interval belongs to the session, not to a plot.**
  - It is kept in the address as `from` and `to` (ISO 8601). Opening the address shows the same interval.
  - It stays the same while switching modules and plotted parameters.
  - It is carried in both directions between the history view and that session's system views.
  - Another session (another uuid) starts from the whole session.
  - The address is updated without a history entry per step.
- **Acquisitions table:** each listed cycle gets a button that sets the interval to that cycle's start and end (to the session's end for a running cycle). This makes runs a quick way to pick a region.
- **Address edge cases:** a `from`/`to` outside the session is clamped into it. An unreadable or empty interval means the whole session. A system view `at` outside the interval is clamped to the interval's nearest end.

### Out of scope

- Changing the plots of the system view: their follow window and zoom stay as they are.
- Filtering the Acquisitions table, the history view's Table mode or CSV export by the interval.
- Applying the interval to plots without a time axis: x–y plots, a long array's latest-reading plot, and plots in the dashboard or live system views.
- Run chips taken from a system view's own widgets, such as the potentiostat queue's finished runs. Those are view-specific. The generic source of runs is the Acquisitions table.
- Growing the interval or the session's end while a session is still recording. As today, the session ends at the moment the page was opened, until a reload.
- A history view for sessions without recording spans gets no bar and keeps the ⇄ slider.
- A bundled date-picker library, or millisecond entry in the pickers.
- Remembering the selected module across the system view and back.
- A database migration.

## Capabilities

### New Capabilities

- `session-interval`: the interval of a recorded session that the history view and the historical system view look at. It covers the session bar and its brush, pickers and presets, how the history view's plot and the interval follow each other, the interval in the address, and carrying it across modules and pages.

### Modified Capabilities

- `system-view-history`: the timeline spans the session interval instead of the whole session, and the cursor is kept inside it. Playback moves the interval along. The address carries the interval next to `at`.
- `acquisition-cycle-browser`: a listed cycle can set the session interval to its own time.

## Impact

- **Components:**
  - a new session bar function component with a colocated hook (overview, brush, pickers, presets) and pure, node-tested helpers in `assets/js/session_interval.mjs`;
  - `SecantServiceWeb.SystemView.Timeline` becomes the detail track over the interval.
- **LiveViews:**
  - `NodeBrowserLive.Index` reads the session's recording spans, keeps the interval in its assigns and the address, and carries it on module switches and on links to system views;
  - `NodeBrowserLive.System` keeps the interval, clamps the cursor into it, moves it during playback, and carries it on its "Recording" link and on reloads after a change of system definitions.
- **Chart hook:** a historical plot inside the history view's interval host zooms to the interval when it loads and when the bar changes. It reports its own zoom back to the bar. `HistoryDB` hides the ⇄ slider button there.
- **Acquisitions table:** a per-row button in `acquisition_cycles.ex`.
- **CI:** the new node test file joins the `node --test` list in `.github/workflows/ci.yml`.
- **Database:** no migration. The history view adds one small query per page load: the session's recording spans. See design.md.
