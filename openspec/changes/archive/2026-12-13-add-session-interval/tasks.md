# Tasks

Start after `mark-acquisition-activity` is archived (design.md, Risks).

## 1. Interval rules on the server

- [x] 1.1 Create `SecantServiceWeb.SessionInterval` with `parse/2`, `query/1`, `bounds/2` and `clip/2` (design.md Decision 1). Write `test/secant_service_web/session_interval_test.exs` covering:
  - every "The interval in the address" scenario (clamped ends, unreadable values, only one of the two, `from >= to`);
  - an interval equal to the whole range giving `nil`;
  - `clip/2` cutting gaps at both edges and dropping gaps outside;
  - `query(nil) == []`.

  Verify it passes.

## 2. The session bar

- [x] 2.1 Create `assets/js/session_interval.mjs` with the pure helpers of design.md Decision 2:
  - `moveBrush`, `resizeBrush`, `centreAt`;
  - `pickStart`, `pickEnd`;
  - `presetsFor`, `presetInterval`;
  - `isWhole`;
  - `toLocalInput`, `fromLocalInput`.

  Write `assets/js/session_interval.test.mjs` covering every scenario of "Brushing the interval", "Date and time pickers" and "Presets":
  - against both session ends;
  - the keep-the-width rule;
  - system- and history-mode anchoring;
  - a 47-minute session offering only 10 min and "all";
  - invalid picker text giving `null`.

  Add the file to the `node --test` list in `.github/workflows/ci.yml`, and verify `node --test assets/js/session_interval.test.mjs` passes.
- [x] 2.2 Create `SecantServiceWeb.SessionInterval.Bar` (a function component with a colocated hook), as in design.md Decision 2:
  - the overview track with hatched gaps, the brush and its edge handles (8 px minimum), and a cursor tick in system mode;
  - the two `datetime-local` fields (`step="1"`, `min`/`max` set to the session);
  - the preset `join` row;
  - local drawing while a gesture runs;
  - throttled `"interval"` in system mode and `"interval_end"` at gesture end;
  - the `session-interval` / `session-interval:plot` window events;
  - handling of the server's `"session-interval"` push.

  Load the `daisyui` skill first, and give the bar, the fields and the presets stable DOM ids. Verify with a component render test that the `data-*` attributes and ids are present, and check both themes with a screenshot via the `run-app` skill.

## 3. System view: detail track over the interval

- [x] 3.1 In `NodeBrowserLive.System`:
  - add the `interval` assign;
  - render `<.bar mode="system">` above the timeline, and the timeline with `SessionInterval.clip(range, interval)`;
  - handle `"interval"` / `"interval_end"`, clamping the cursor into the interval (design.md Decision 3);
  - clamp scrubs to the interval;
  - make Play restart only from the session's end;
  - make `patch_at/1` write `at`, `from` and `to`;
  - make `handle_params` parse the interval before `at`, with the cursor at the interval's end when `at` is absent.

  Extend `test/secant_service_web/live/system_history_live_test.exs` with the scenarios:
  - "Detail track of an interval";
  - "Fine steps in a short interval" (assert the detail track's `data-start`/`data-end`);
  - "Time outside the interval";
  - "Interval without a time";
  - "Brushing away from the cursor";
  - "Cursor inside the new interval";
  - "Playing from the interval's end".

  Verify the file passes.
- [x] 3.2 Make playback move the interval forward when the cursor passes its end, keeping the width inside the session, also across a gap. Patch the address with the interval when playback stops. Add tests for "Playing past the interval", for a jump over a gap that lands beyond the interval, and for paging at the session's end, using the existing fake clock and tick. Verify they pass.
- [x] 3.3 Carry `query(interval)` on the "Recording" back link and on the system-definitions reload (`handle_info({:system_definitions, _}, _)`). Test "Back to the history view" and that a definitions reload keeps `from`/`to`. Verify they pass.

## 4. History view: the interval as the plot's zoom

- [x] 4.1 In `NodeBrowserLive.Index`:
  - read the session's spans at mount into `session_range` (`:none` without spans);
  - parse `from`/`to` in `handle_params` into `interval`;
  - render `<.bar mode="history">` above the module rail and panel when `session_range != :none`;
  - wrap the panel in a host with `data-session-interval`;
  - handle `"interval_end"` with a `replace: true` patch;
  - keep `query(interval)` on `select_module` and on the system-definitions reload.

  Extend `test/secant_service_web/live/node_browser_live_test.exs` with:
  - "Nothing chosen";
  - "A chosen interval";
  - "Clicking through modules" (address and host attribute kept across `select_module`);
  - "Another session";
  - "Sharing a region";
  - "Session without recording spans" (no bar, `from`/`to` ignored).

  Verify the file passes.
- [x] 4.2 Make the system-view links follow the interval. Turn `view_paths` into a render-time function of the interval, used by `system_links.ex` and the module panel. Test "To the system view": the "System view" button and the systems list carry `from`/`to`. Verify it passes.
- [x] 4.3 Add a `range_slider` attr to `HistoryDB` (default `true`), passed through `ModuleDetail`, that hides the ⇄ button. Set it to `false` from `Index` while the bar is shown. Assert in the node browser test that `#rangeslider-btn-*` is absent with the bar and present without spans, and in the dashboard test that it is still present. Verify both pass.
- [x] 4.4 Create `assets/js/charts/interval.mjs`, a mixin of the EChartsChart hook modelled on `cursor.mjs` (design.md Decision 4):
  - `_intervalOn()`;
  - applying the host's interval after the initial option;
  - applying `session-interval` window events under an own-zoom flag (`start: 0, end: 100` for the whole session);
  - reporting user zooms, pans and the reset tool as `session-interval:plot` (`null` at 0–100 %).

  Put the decision logic (own move or user move, whole or window) in pure exported functions, and test them in `assets/js/charts/interval.test.mjs`, added to the CI list. Wire the mixin into `echarts_chart.js`. Verify `node --test` passes for it.
- [x] 4.5 Check the two-way link in the running app with the `run-app` skill and a one-off Playwright script in the scratchpad, on `/browse/node/<uuid>?module=galvanostat`:
  - a brush drag zooms the plot and updates the address after release;
  - a wheel zoom moves the brush and the pickers;
  - the reset tool returns to "all" and drops `from`/`to`;
  - a module switch opens the next plot at the interval;
  - x–y and latest-reading plots are unaffected.

  Record the result in the PR description.

## 5. Acquisitions table

- [x] 5.1 Add a per-row button to `acquisition_cycles.ex`, shown only when the page has a session bar. `Index` handles `"cycle_interval"` from the times the button carries: it uses the cycle's start and end (the session's end for a running one), clamps them, assigns the interval, patches the address and pushes `"session-interval"` (design.md Decision 5). Extend `test/secant_service_web/live/node_browser_acquisitions_test.exs` with "Finished cycle", "Running cycle" and "Session without a bar". Verify it passes.

## 6. Integration

- [x] 6.1 On the potentiostat session in the running app, check with screenshots in both themes that:
  - the system view's 1 h preset gives a detail track of one hour;
  - arrow keys step 18 s;
  - "Recording" opens the history view at the same interval;
  - "System view" from there opens it again;
  - opening another node's history view shows its whole session.
- [x] 6.2 Run `mix precommit` and fix anything it reports.

## 7. Review fixes (PR #268)

- [x] 7.1 Span the history plot's time axis over the session, widened to readings beyond it (`plotBounds`, `boundAxes`), and redraw it when the session grew past it. ECharts slid an interval past a module's readings back onto them. Mark the redraw's restored window as the plot's own. Extend `interval.test.mjs`.
- [x] 7.2 Apply a typed time when the picker is left or Enter pressed, and show the interval as it became on leaving.
- [x] 7.3 Read the session's spans again on a module switch and before a cycle's action, so a cycle after the page opened is not clamped away. Extend `node_browser_acquisitions_test.exs`.
- [x] 7.4 Ignore malformed `"interval_end"` and `"cycle_interval"` events instead of crashing.

## Workflow follow-up

- Archive the change after review and merge, and sync the `session-interval`, `system-view-history` and `acquisition-cycle-browser` specs.
