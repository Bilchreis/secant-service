# Design

## Context

- **System view timeline.**
  - `SecantServiceWeb.SystemView.Timeline` is a function component with a colocated hook. It reads `data-start`, `data-end`, `data-at` and `data-gaps` and draws a track with gaps and a cursor.
  - While the user drags or holds a key, it ignores the server's cursor. It pushes `"scrub"` at most every 100 ms and one `"scrub_end"` at the end.
  - Its pure parts (`fractionAt`, `timeAt`, `keyStep`, `gapLayout`) are in `assets/js/system_timeline.mjs`. `keyStep` is already relative to `start`/`end`, and `gapLayout` already clips gaps to them.
- **System view LiveView.**
  - `NodeBrowserLive.System` keeps `range` (`%{start, end, gaps}`, built by `History.range/3` from `Gaps.from_spans/2`), `wanted`, `shown`, `reading` and `playing`.
  - Ticks advance with `History.advance/3`. `patch_at/1` writes `?at=` with `replace: true`. `handle_params/3` clamps `at` with `History.clamp/2`.
  - Its plots follow the cursor through `assets/js/charts/cursor.mjs`. They find their host by `closest("[data-sv-cursor]")`, centre a `FOLLOW_MS` window with `dispatchAction({type: "dataZoom"})`, and mark their own moves with `_ownZoom` so `_noteZoom` ignores them.
- **History view.**
  - `NodeBrowserLive.Index` holds `selected_module` (in `?module=`) and `plot_param` (not in the address). A module switch is a `push_patch`.
  - It reads no recording spans today: the plot gets its gaps through `PlotDB` on its own.
  - Links to system views come from `view_paths`, which `systems_for/1` builds at mount and which `system_links.ex` and the module panel pass on.
- **History plot.**
  - `HistoryDB`, a LiveComponent shared with the dashboard, loads a thinned overview of the whole recording. After a zoom or pan, `HistoryWindow._fetchWindow` (`history_window.js`) asks for the visible window, debounced by 250 ms.
  - The ⇄ button (`rangeslider-btn-<id>`) dispatches `toggle-rangeslider`, which opens an ECharts slider.
  - The time axis spans the data, not the session.
- **CI** runs an explicit list of `node --test` files (`.github/workflows/ci.yml:93`).
- **`mark-acquisition-activity`** (11/12 tasks) touches `echarts_chart.js` and `history_window.js` too. This change should start after it is archived.

## Goals / Non-Goals

**Goals:**
- One bar component and one set of pure interval helpers, used by both pages.
- The server is the source of truth for the interval in the address. While a gesture runs, the client draws it locally, as the timeline already does for the cursor.
- No new kind of query. On the history view, an interval change costs what a zoom costs today.

**Non-Goals:**
- Changing the history plot's axes. Its time axis keeps spanning the data, and the interval acts as a zoom.
- Making `HistoryDB` aware of intervals. Only its hook is, and only inside the history view's host.

## Decisions

### 1. The interval in Elixir: `SecantServiceWeb.SessionInterval`

A pure module shared by both LiveViews:

- `parse(params, range)` → `{from, to}` | `nil`. It reads ISO 8601 `from`/`to` like `History.clamp/2` does, clamps each into `range`, and returns `nil` (whole session) when one is missing or unreadable, when `from >= to`, or when the result covers the whole range.
- `query(interval)` → `[from: iso, to: iso]` or `[]`, for every link and patch.
- `bounds(interval, range)` → `{start, end}`: the interval, or the whole range when `nil`.
- `clip(range, interval)` → a `%{start, end, gaps}` over the interval, with the gaps clipped. This feeds the detail track unchanged.

*Alternative:* keep `from`/`to` as raw strings and let each page clamp them. Rejected, because both pages and every link would repeat the edge cases in the spec's "The interval in the address".

### 2. The bar: `SecantServiceWeb.SessionInterval.Bar`, a function component with a colocated hook

- **The server renders `data-*` attributes:** `start`, `end`, `gaps` (JSON), `from`, `to`, plus `at` on a system view. A `data-mode` of `system` or `history` selects how presets are anchored. The hook builds:
  - a slim overview track (hatched gaps, brush with two edge handles, a cursor tick in system mode);
  - two `<input type="datetime-local" step="1">` fields with `min`/`max` set to the session;
  - a preset row (`join` buttons).
- **Inputs:** the fields live inside the hook's `phx-update="ignore"` element. The server cannot render them, because their values are in the browser's time zone, so the hook formats and parses them. They are not `<.input>`: they belong to no form and are never submitted. The theme's `input input-sm` classes style them.
- **Pure helpers** in `assets/js/session_interval.mjs`, node-tested:
  - `moveBrush`, `resizeBrush` and `centreAt` (each clamped into the session, keeping the width where the spec says so);
  - `pickStart` and `pickEnd` (the keep-the-width rule);
  - `presetsFor(sessionMs)`;
  - `presetInterval(width, {mode, at, from, to, start, end})`;
  - `isWhole`;
  - `toLocalInput(ms)` and `fromLocalInput(str)` (`null` when invalid).
- **Gestures** follow the timeline's pattern. While dragging, the hook ignores the server's `from`/`to` and draws locally. It pushes `"interval"` at most every 100 ms (system mode only), and one `"interval_end"` on pointer-up, picker `change` or preset click. In history mode it pushes only `"interval_end"`, because nothing on the server needs the intermediate steps.
- **Brush edges** get a minimum hit width of 8 px, so they stay grabbable when the interval is a sliver of a three-week session.

*Alternatives:*
- **An ECharts slider as the overview:** rejected. It is tied to one chart, and the system view has no chart to hang it on.
- **flatpickr:** rejected as agreed. It is a dependency, and the native input covers typing and a calendar popup.

### 3. System view: the existing timeline becomes the detail track

`NodeBrowserLive.System` gains an `interval` assign (`nil` or `{from, to}`). It renders:

- `<.bar>` with the session `range`;
- `<.timeline range={SessionInterval.clip(range, interval)} …>`.

The timeline hook needs no change: its `start`/`end` simply become the interval's. Keyboard steps become `width/200`, and the gaps are clipped.

Events and their effects:

- **`"interval"` / `"interval_end"`:**
  1. Clamp with `parse`-like rules and assign.
  2. If `wanted` lies outside, `request/2` the nearest end. The existing single-read pipeline keeps this to one read in flight.
  3. On `"interval_end"`, when not playing, call `patch_at/1`, which now writes `at`, `from` and `to`.
- **Scrub events:** clamp to `bounds(interval, range)` instead of `range`.
- **Play:** restart from `bounds.start` only when `wanted >= range.end` (the session's end, not the interval's), so the spec's "Playing from the interval's end" holds.
- **Tick:** after `History.advance/3`, if `target > to`, set `interval = {min(target, range.end - w), min(target, range.end - w) + w}`. Gaps are handled for free, because the interval starts at wherever the cursor landed.
- **`handle_params`:** parses `from`/`to` and then `at` (clamped into the interval). When `at` is absent and an interval is given, the cursor goes to the interval's end.

*Alternative:* keep the cursor outside the interval and show an edge marker. Rejected: an "off-track" state and a state on screen that the detail track can't point at would confuse more than the clamp does.

### 4. History view: the interval is a zoom, driven from the client

`NodeBrowserLive.Index`:

- reads the session's spans at mount, and again on a module switch and before a cycle's action (a session still recording has grown since; `SecNodes.spans_of_session/1`), and builds `session_range` with `Gaps.from_spans/2` and `History.range/3` (no readings: `nil`, `nil`). Without spans it is `:none`: no bar, `from`/`to` ignored, ⇄ kept;
- parses `from`/`to` in `handle_params` into `interval`;
- `push_patch`es `?module=…&from=…&to=…` (`replace: true`) on `"interval_end"`;
- keeps `query(interval)` on every module switch, on its system-definitions reload, and on `view_paths`. Those become a function of the interval at render instead of a mount-time map.

It wraps the module panel in a host carrying `data-session-interval="from,to"` (empty for the whole session), and the session's `data-session-start` and `data-session-end`.

The chart hook gets a small mixin, `assets/js/charts/interval.mjs`, modelled on `cursor.mjs`:

- **Host:** `_intervalOn()` is true for a window-fetching plot inside `[data-session-interval]`.
- **Time axis:** the plot's time axes span the session, widened to any readings beyond it (`plotBounds`, applied with the system view's `boundAxes`). ECharts slides a `dataZoom` window that leaves the axis back onto it, keeping its width (checked against ECharts 6.1): on an axis of the readings alone, an interval past a module's last reading would show earlier readings under the bar's times, and the next pan would write that shifted window into the address. On a session-wide axis every interval is shown as asked, a stretch without readings as empty. When the session has grown past the axis since the plot was drawn, the plot is drawn again before it zooms.
- **Plot opens:** after the initial option is applied, it reads the host's attribute and dispatches `dataZoom` with `startValue`/`endValue`, under an `_ownZoom`-style flag. The normal `_onWindowMoved` then fetches the detail.
- **Bar → plot:** the bar hook dispatches a `window` CustomEvent, `session-interval` `{from, to}` (`null` meaning the whole session). The plot applies it the same way, with `start: 0, end: 100` for `null`.
- **Plot → bar:** in the `datazoom` / `restore` handler, unless the move is its own (its opening zoom, the bar's interval, or a redraw restoring its window), the plot dispatches `session-interval:plot` with the visible window, or `null` when it shows the whole axis. The bar redraws, then pushes `"interval_end"` debounced by 250 ms (the same delay as the window fetch).
- **Server-originated changes:** the acquisitions button and browser back/forward. The server `push_event`s `"session-interval"` to the bar, which forwards it to the plot. The bar is the client-side hub, so there is one path into the plot.
- **Slider:** `HistoryDB` gets a `range_slider` attr (default `true`), passed through `ModuleDetail`, that hides the ⇄ button. `Index` sets it to `false` when it shows the bar.

*Alternatives:*
- **Cutting the interval to the plot's readings** instead of widening the axis: rejected. The plot would show less than the bar says, and an interval with no readings at all has no window to show.
- **Every interval change through the server and back as a `push_event`:** rejected. It is a round trip per brush step, and the plot already zooms locally.

### 5. Acquisitions row: a server event

Each row gets a small button (`phx-click="cycle_interval"`) carrying the cycle's `started_at` and `ended_at` in ms (`phx-value-from`, `phx-value-to`; no `to` while the cycle runs). A stream keeps no rows on the server, and reading the cycle again would be a query, so the button carries its times. They are only an interval, clamped into the session like any other. `Index` uses `range.end` for a running cycle, clamps the result with `SessionInterval`, assigns it, patches the address, and `push_event`s `"session-interval"`.

## Risks / Trade-offs

- **A module click right after a wheel zoom**, inside the 250 ms debounce, opens the next plot at the old interval. → The bar flushes its pending `"interval_end"` on `pointerdown` anywhere outside the plot, and LiveView handles events in order, so the click sees the new interval. The cost of a miss is one stale plot, fixed by the next zoom.
- **The sticky controls on the system view grow** by about 60 px (overview, pickers, presets). → Keep the overview at 12 px and put the pickers and presets on one wrapping row with the play controls.
- **A history plot's whole view shows the whole session**, with empty stretches where a module has no readings. → It lines up with the bar above it, and readings outside the session still show.
- **A typed time applies when the picker is left or Enter pressed**, not on each `change`: Chrome reports every edited part of a `datetime-local` field, and an hour typed before its minutes would move the interval.
- **`datetime-local` behaves differently across browsers:** Firefox has no time popup, Safari < 14.1 had no picker. → Typing always works, and the brush and presets remain.
- **The session's end differs slightly between pages.** The history view uses spans only, while the system view also extends the end to the last reading of its parameters (node clock ahead). → `parse` clamps a carried interval into each page's own range, so a carried interval at most loses a few seconds at the end.
- **Conflicts with `mark-acquisition-activity`** in `echarts_chart.js`. → Start after it is archived. The new mixin is a separate file with two call sites.

## Query count and payload

- **History view load:** +1 query, the session's spans. A long recording has one span per connection stretch: tens, rarely hundreds. The gaps go out as a `data-gaps` attribute of ~30 bytes per gap, a few KB at most. Without `from`/`to` the plot's load is unchanged. With them it is the overview plus one window fetch, the same as opening and then zooming.
- **History view interval change** (brush, picker, preset, plot zoom, acquisitions button): one window fetch, as a zoom today. No query on the server for the address patch.
- **Module or parameter switch at an interval:** the plot's existing overview load plus one window fetch.
- **System view:** no new queries. An interval change that moves the cursor costs one state read (the spec's < 100 ms path). Playback paging costs nothing extra.

## Migration Plan

No database migration and no stored data change. Deploying is a normal release. Old addresses without `from`/`to` behave as today. Rollback is a revert: an address with `from`/`to` then ignores them.
