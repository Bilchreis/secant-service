# Design

## Context

See [proposal.md](./proposal.md) for motivation and scope.

Currently, SECoP readings travel through four layers before rendering:

1. `SecantService.NodeValues` receives `{:value_update, mod, param, [value, qualifiers]}` and `{:error_update, mod, param, [cls, msg | qualifiers]}` from `secant_client`. `remove_timestamp/1` strips `:t` / `"t"` before comparing old and new reports, returning `:equal` (neither updating ETS nor broadcasting) when only `t` changes.
2. `SecantServiceWeb.DashboardLive.Index` routes `{:value_updates, node_id, batch}` via `send_update/2` to `ParameterValueDisplay` and `ModuleIndicator`. `ParameterValueDisplay.assign_current/2` and the `Set` reply handler both discard `_qualifiers`.
3. `SecantServiceWeb.SystemsLive.Show.apply_batch/3` also strips `:t` / `"t"` with `without_t/1` before updating `sys.values`. `SystemView.Widgets.lookup/4` discards `_qualifiers`. System views do not declare `"pollinterval"` in `reads`, so `sys.values` does not contain module poll intervals.
4. `SecantServiceWeb.Components.LocalTime` (`origin/main`) already establishes the app's single time-zone display convention: server-render `dd.mm.yyyy hh:mm[:ss] UTC` and rewrite on the client in the browser's local time zone with short zone name (`Intl.DateTimeFormat(..., { timeZoneName: "short" })`). Issue #259 (developer-details toggle) has not landed yet and proposes a `data-dev` attribute on `<html>`.

## Goals / Non-Goals

**Goals:**
- Preserve SECoP qualifiers (`t`, `e`, etc.) and a separate server `received_at` fallback from `NodeValues` through all live dashboard and system-view display surfaces.
- Keep steady polled read-only sensors fresh without flooding LiveView or breaking layout in compact cards, fixed-width `sv_value` columns, or SVG diagrams.
- Update relative reading age and staleness transitions every second on the client using one shared timer and zero LiveView server re-renders per tick.
- Keep staleness logic pure and injectable (`now_ms`) for deterministic ExUnit and LiveView tests.
- Provide a clean CSS seam (`html[data-dev]`) for issue #259 without implementing the toggle UI here.

**Non-Goals:**
- No database migrations, schema changes, or changes to TimescaleDB `readings` hypertables or continuous aggregates.
- No changes to plot queries, recording pipelines, or data-browser history tables.
- No changes to long-running node supervision lifecycles (`NodeSupervisor` / `NodeStatem`).

## Decisions

### 1. Separate `received_at` field + throttled `t`-only broadcast in `NodeValues`

- **Decision**:
  - Store `received_at` (Unix milliseconds, `System.system_time(:millisecond)`) as a top-level key on processed parameter maps whenever a non-nil `data_report` or `error_report` is processed (including initial ETS load in `get_val_map/2`). Never synthesize `:t` / `"t"` inside `qualifiers`.
  - Keep `remove_timestamp/1` (ignoring `:t`, `"t"`, and `:received_at`) to classify incoming reports into three outcomes:
    1. **Substantive change** (value, error, or non-`t` qualifier such as `e` changed): update GenServer state + ETS immediately and enqueue in `pending` (published on the existing `:values_publish_interval`, default 250 ms).
    2. **Timestamp-only refresh** (same value/error/non-`t` qualifiers, newer `t` or absent `t` with newer `received_at`): update GenServer state + ETS immediately so snapshots and ETS lookups always see the latest timestamp, and enqueue in `pending` only when at least `:values_timestamp_publish_interval` (default `1_000 ms`) has elapsed since the last broadcast for `{module, accessible}` (tracked via `last_published_at` using `System.monotonic_time(:millisecond)`).
    3. **Identical timestamp** (same `t` repeated): return `:equal` without updating or broadcasting.
- **Rationale**: Storing `t` immediately keeps `get_snapshot/1` and ETS reads exact; throttling `t`-only broadcasts to ~1 s caps LiveView traffic on sub-second steady sensors while ensuring 1 Hz+ sensors stay fresh and value changes remain unthrottled at 250 ms. Keeping `received_at` separate preserves protocol fidelity for SECoP developers checking whether a node actually sent `t`.
- **Alternatives considered**:
  - *Broadcast every `t`-only update in the 250 ms batch*: causes 4× more LiveView updates on 10 Hz steady sensors and triggers `derive/2` across system views unnecessarily.
  - *Keep `NodeValues` value-change-only*: breaks freshness on steady sensors, causing healthy polling channels to grey out as stale.

### 2. Staleness threshold and read-only scope

- **Decision**:
  - Create a pure helper module `SecantServiceWeb.ValueFreshness` that computes:
    - `extract/1`: extracts `ts_ms` (from numeric `:t` / `"t"` in seconds → `round(t * 1000)`, falling back to `received_at`), `source` (`:t | :received_at | nil`), `e` (`:e` / `"e"`), and raw `qualifiers`.
    - `pollinterval_ms/1`: extracts positive numeric `pollinterval` seconds from a processed report → `round(seconds * 1000)`, else `nil`.
    - `threshold_ms/1`: `10 * pollinterval_ms` when positive, else `60_000` (60 s).
    - `show_age?(ts_ms, threshold_ms, now_ms)`: `true` only when `is_integer(ts_ms)` and `now_ms - ts_ms > threshold_ms` (inline age appears only once past the staleness threshold).
    - `stale?(ts_ms, threshold_ms, readonly?, now_ms)`: `true` only when `readonly? == true`, `is_integer(ts_ms)`, and `now_ms - ts_ms > threshold_ms`.
  - Apply stale styling **only** to `readonly` parameters other than `status` (including `value`, acquisition channel `value`, and other read-only measurements). Writable parameters (`target`, `pollinterval`, etc.) and `status` (`ModuleIndicator`, `sv_status`, and `status` parameter rows) carry freshness metadata and hover/focus details but never grey out.
- **Rationale**: In SECoP, writable setpoints and configuration parameters normally only update on connect or explicit `Set`, and many nodes only emit asynchronous `status` updates when the module's state actually changes. Greying them out after 60 s would create constant false alarms. Pure functions with explicit `now_ms` make boundary conditions trivially testable.
- **Alternatives considered**:
  - *Grey out all parameters uniformly*: marks `target` and config parameters stale on every card, training users to ignore stale styling.

### 3. Routing `pollinterval` to dashboard components and system views

- **Decision**:
  - **Dashboard**: `ParameterValueDisplay` reads the module's current `pollinterval` from `{:service, node_id}` ETS on mount (`{:data_report, mod_atom, :pollinterval}`). In `DashboardLive.Index`, when a batch contains `{module, "pollinterval"}`, `update_components/6` sends `pollinterval_update: data_report` to that module's mounted card/inspector `ParameterValueDisplay`s (excluding `status`, which never greys out).
  - **System views**: Add `poll_intervals: %{}` (`%{role_path => pollinterval_ms | nil}`) to `SecantServiceWeb.SystemView.Context`. `SystemsLive.Show` populates `sys.poll_intervals` from the initial `values` snapshot for every matched role module and maintains a `poll_index` (`%{module_name => [role_path]}`) to update `sys.poll_intervals` when `{module, "pollinterval"}` arrives in a batch—without adding `"pollinterval"` to `reads` or re-rendering for other unread parameters.
  - Remove `without_t/1` from `SystemsLive.Show.apply_batch/3` so throttled timestamp-only updates from `NodeValues` reach `sys.values`.
- **Rationale**: System views shouldn't have to modify existing `reads` declarations (especially external `SECANT_SYSTEMS_DIR` views) just to get accurate `pollinterval`-based staleness thresholds. `pollinterval` changes rarely, so live updates have negligible cost.

### 4. Shared 1-second client ticker and colocated hook (`ValueFreshness`)

- **Decision**:
  - Implement a reusable component module `SecantServiceWeb.Components.ValueFreshness` containing a colocated hook `.ValueFreshness` (reusing the same `dd.mm.yyyy hh:mm:ss ZONE` browser-local formatter logic as `LocalTime`).
  - Maintain a single module-level `Set` of active live hook elements and **one** `setInterval(..., 1000)` started when the first live element mounts and cleared when the last one is destroyed.
  - Elements pass metadata via `data-*` attributes (`data-ts-ms`, `data-ts-source`, `data-threshold-ms`, `data-readonly`, `data-mode`, `data-e`, `data-base-title`).
  - On `mounted()`, `updated()`, and each 1 s tick (live mode only):
    - Compute `elapsedMs = Math.max(0, Date.now() - tsMs)` (clamped at 0 so slight clock skew never displays negative durations).
    - Update any `[data-freshness-age]` child text (`"updated 3 s ago"`, `"updated 2 min ago"`, `"updated 1 h ago"`, `"updated 2 d ago"`).
    - Update any `[data-freshness-abs]` child text (the `html[data-dev]` inline element) with the browser-local absolute timestamp.
    - Update `title` (HTML) or `<title data-freshness-title>` (SVG) and focus popover text with base text + relative age (live mode) + local absolute timestamp + `e` qualifier.
    - For live read-only elements, toggle `data-value-stale="true" | "false"` when `elapsedMs > thresholdMs`.
  - Historical mode (`data-mode="historical"`): formats the recorded timestamp into browser-local time on `mounted()`/`updated()` for hover/focus details, never registers with the 1 s ticker, and never sets `data-value-stale="true"`.
- **Rationale**: One shared interval handles 100+ mounted parameters with minimal CPU and zero LiveView diffs per second. Computing age from the absolute `ts_ms` prevents drift or wobble across LiveView patches and network jitter.
- **Alternatives considered**:
  - *Per-component `setInterval`*: spawns dozens/hundreds of unaligned timers on large nodes.
  - *Server-side periodic tick*: creates continuous LiveView diffs and wire traffic for every viewer.

### 5. Surface-specific layout, hover/focus details, and styling tokens

- **Decision**:
  - **Dashboard `:hero` & Inspector `:row`** (`ParameterValueDisplay` + `ValueDisplay`): render inline relative age (`"updated X s ago"`) only once elapsed time exceeds the staleness threshold (`10 × pollinterval`, or `60 s` fallback), inside a reserved `min-h-4 leading-4` metadata row with `tabular-nums whitespace-nowrap` so neither vertical height nor horizontal width jitters as seconds tick or cross the threshold. On dashboard cards (`location == "module_dash"`, including custom system cards such as MFC cards), restrict inline age to main module parameters (`value`, `target`); secondary/config parameters (e.g. `gastype`) and `status` omit inline age while still exposing hover/focus timestamp details. Also preserve qualifiers from `Set` replies (`{:changed, _, _, [value, qualifiers]}`) directly in `ParameterValueDisplay`.
  - **Dashboard `:target`**: compact single line preserved; expose age, absolute time, and `e` on hover/focus without adding an inline age row. Never sets `data-value-stale="true"`.
  - **Dashboard `ModuleIndicator`** (cards, inspector, rail): attach freshness metadata from `status_value` and integrate relative age and timestamp details into its hover/focus tooltip, while never setting `data-value-stale="true"` (since nodes often send `status` updates only on state change). Existing offline/paused styling when `node_state != :initialized` is preserved.
  - **System views (`sv_value`, `sv_status`, `sv_svg_text`)**:
    - Layout-safe by default: no extra inline age text on `sv_value` (preserving `width={N}`, tables, and inline sentences), `sv_status`, or SVG `<text>`.
    - Add opt-in `attr :freshness, :boolean, default: false` on `sv_value` for views that want inline `"updated X s ago"` text once past the staleness threshold.
    - `sv_value` and `sv_svg_text` expose hover/focus details (including SVG `<title data-freshness-title>`) and set `data-value-stale` when stale in `:live` mode for read-only parameters other than `status`. `sv_status` exposes hover/focus timestamp details and never sets `data-value-stale`.
    - All three read freshness inside `derive/3` so LiveView only diffs the widget whose own timestamp/value/pollinterval changed.
  - **Hover and keyboard focus**: HTML freshness wrappers set `title` (never clipped by `overflow-hidden` cards) and `tabindex="0"` with a lightweight `:focus-visible` readout / `aria-description` or unobtrusive CSS focus popover so keyboard users can inspect timestamp + `e` details as well as mouse users, without shifting layout.
  - **Theme tokens (`assets/css/app.css`)**: Style `[data-value-stale="true"]` strictly with existing CSS variables (`var(--color-muted)` and reduced opacity), never hard-coded hex colours. Use a distinct attribute `data-value-stale` so it does not collide with `card_shell`'s existing `data-stale` (which tracks disconnected/paused node state).
  - **Developer details seam (`assets/css/app.css`)**: `.sc-dev-detail { display: none; }` and `html[data-dev] .sc-dev-detail { display: inline-flex; }` so #259 activates inline absolute timestamps and `e` qualifiers automatically.

### 6. Database migrations and query impact

- **Database migrations**: None. Existing TimescaleDB `readings` hypertables and continuous aggregates are untouched.
- **Plot / query impact**: None. Live views read only from in-memory `NodeValues` / ETS state. Historical system views perform the exact same queries and payload sizes as today (0 additional queries on long recordings), using the `t` already attached to each processed reading by `SystemView.History.processed/2`.

## Risks / Trade-offs

- **[Node clock ahead of or behind browser clock]** → Clamping client elapsed time at `0` prevents negative ages for slight positive skew. If a node's clock is significantly behind the browser clock (e.g., an unsynchronized embedded controller running minutes slow), its readings may immediately appear stale even while polling; displaying the raw absolute `t` on hover/focus makes clock skew immediately diagnosable during commissioning (which is itself valuable for SECoP developers).
- **[System view `derive/3` re-runs on throttled `t`-only batches]** → `NodeValues` throttles `t`-only refreshes to ~1 s per parameter, and `Widgets.derive/3` compares derived outputs per widget so only widgets bound to the updated parameter send a small attribute diff (`data-ts-ms`). Widgets for other parameters send zero bytes.
- **[Existing tests asserting `t`-only updates are dropped]** → `test/secant_service/node_values_test.exs` and `test/secant_service_web/system_view_test.exs` currently assert that `t`-only updates return `:equal` / `:unchanged`. These tests will be updated to verify the new throttled propagation and identical-`t` suppression behavior.
- **[Historical `e` qualifier availability]** → `readings` currently stores `value_*` and `timestamp`, not a separate `e` column; historical system views will show recorded `timestamp` on hover/focus and gracefully render `e` whenever a processed reading includes it (e.g. in tests or future storage extensions).
