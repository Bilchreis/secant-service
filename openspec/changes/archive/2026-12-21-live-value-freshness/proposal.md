# Proposal

## Why

Live parameter values on the dashboard and in system views currently drop their SECoP qualifiers (`t` timestamp and `e` uncertainty) before reaching the UI, and both `NodeValues` and `SystemsLive.Show` suppress timestamp-only updates when a reading's value is unchanged. As a result, a frozen poll loop, hung driver, or stuck sensor looks identical to an actively polling channel—misleading scientists, blocking commissioning checks, and hiding protocol qualifiers (`t`, `e`) from SECoP developers.

## What Changes

- Retain SECoP reading qualifiers (`t`, `e`, and any other qualifiers) and record a separate server `received_at` fallback timestamp in `SecantService.NodeValues` without synthesizing a fake `t` qualifier.
- Store every timestamp refresh in `NodeValues` state and ETS, keep 250 ms batching for value/error changes, and forward timestamp-only refreshes on a throttled cadence (~1 s) so steady polled sensors remain visibly fresh without flooding LiveView.
- Update `SystemsLive.Show` so timestamp-only updates reach `sys.values` and each role module's `pollinterval` is tracked in `sys.poll_intervals` without requiring system views to declare `pollinterval` in `reads`.
- Preserve qualifiers (including on `Set` replies) in `ParameterValueDisplay`, `ValueDisplay`, `ModuleIndicator`, and `SystemView.Widgets`.
- Show live freshness across the UI using a single shared 1 s client ticker (no LiveView re-renders per tick) and semantic theme tokens from `assets/css/app.css`:
  - **Dashboard cards (`:hero`) & Inspector (`:row`)**: inline relative age (`"updated X s ago"`), stale greying for read-only parameters, and hover/focus details (absolute local time + `e` qualifier when present).
  - **Dashboard `:target` & `ModuleIndicator`**: layout-safe hover/focus details; neither writable `:target` nor `status` (`ModuleIndicator`) greys out as stale (since nodes often send `status` updates only on state change).
  - **System views (`:live`)**: layout-safe stale greying (read-only parameters other than `status`) and hover/focus details on `sv_value`, `sv_status`, and `sv_svg_text`, plus an opt-in `freshness` attribute on `sv_value` for inline relative age.
  - **System views (`:historical`)**: no live 1 s ticker or live-clock staleness; hover/focus displays the recorded timestamp (and `e` qualifier if present).
- Apply stale greying only to `readonly` parameters other than `status` when older than `10 × pollinterval` (when the module has a positive `pollinterval`) or `60 s` otherwise; writable settings (`target`, `pollinterval`, etc.) and `status` show hover/focus timestamp details but never grey out.
- Format absolute timestamps to match `SecantServiceWeb.Components.LocalTime` (UTC server fallback, browser local time with short zone name on client).
- Render inline absolute timestamp and `e` qualifier elements hidden by default and revealed via CSS when `html[data-dev]` is present, providing a clean seam for issue #259 (developer-details toggle).

### Out of Scope

- **Developer-details toggle UI (issue #259)**: adding the top-bar toggle, `localStorage` persistence, and SECoP `visibility` filtering is tracked separately in #259; this change only exposes the `html[data-dev]` CSS hook for inline timestamp/`e` details.
- **Data browser history tables**: history tables already display timestamps and are unchanged.
- **Database schema or recording changes**: `readings` hypertables and continuous aggregates are unchanged (historical system views read the existing `reading.timestamp` and any available qualifiers without schema migrations).
- **Configurable app-wide time zone override**: absolute times follow the existing `<.local_time>` convention (browser local time zone with short zone label).

## Capabilities

### New Capabilities
- `live-value-freshness`: Retain reading qualifiers (`t`, `e`) and receive-time fallbacks through `NodeValues` and live dashboard components, display client-ticking reading age, apply theme-token stale styling to read-only parameters based on `pollinterval` (or 60 s fallback), and expose hover/focus plus `html[data-dev]` inline timestamp and uncertainty details.

### Modified Capabilities
- `system-views`: Live system views propagate throttled timestamp-only refreshes for read parameters and track each role module's `pollinterval` for staleness thresholds without requiring views to declare `pollinterval` in `reads`.
- `system-view-widgets`: `sv_value`, `sv_status`, and `sv_svg_text` expose reading freshness—layout-safe stale styling for read-only parameters and hover/focus timestamp/`e` details in live mode (with opt-in inline age on `sv_value`), and static recorded timestamp/`e` details without live ticking or live staleness in historical mode.

## Impact

- **Backend / data flow**: `SecantService.NodeValues`, `test/secant_service/node_values_test.exs`.
- **Dashboard UI**: `SecantServiceWeb.DashboardLive.Index`, `ParameterValueDisplay`, `ValueDisplay`, `ModuleIndicator`, `DashParameter`, `ModuleGrid`, `ModuleDetail`, `Systems.Components`, plus a new pure freshness helper and colocated client hook.
- **System views**: `SecantServiceWeb.SystemsLive.Show`, `SecantServiceWeb.SystemView.Context`, `SecantServiceWeb.SystemView.Widgets`, `test/secant_service_web/system_view_test.exs`, `test/secant_service_web/components/system_view_widgets_test.exs`.
- **Styling**: semantic stale-state and `html[data-dev]` inline detail rules in `assets/css/app.css`.
- **No database migrations, no new dependencies, and no changes to long-running node supervision or recording pipelines.**
