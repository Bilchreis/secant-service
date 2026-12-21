# Tasks

## 1. Freshness Helpers, Styling Tokens, and Shared Client Ticker

- [x] 1.1 Create `SecantServiceWeb.ValueFreshness` with pure helpers (`extract/1`, `pollinterval_ms/1`, `threshold_ms/1`, `stale?/4` taking an explicit `now_ms`, `format_age/2`, `format_utc/1`, `format_e/2`, and `tooltip_text/3`) and add unit tests in `test/secant_service_web/value_freshness_test.exs` covering `t` vs `received_at` fallback, `10 × pollinterval` and 60 s thresholds, read-only vs writable staleness, negative-skew clamping, and `e` formatting; verify with `mix test test/secant_service_web/value_freshness_test.exs`.
- [x] 1.2 Add semantic `[data-value-stale="true"]` rules (using theme variables `--color-muted` / `--color-st-off`), hover/focus tooltip rules, and `.sc-dev-detail` / `html[data-dev]` visibility rules in `assets/css/app.css`, and create `SecantServiceWeb.Components.ValueFreshness` with the single shared 1 s `.ValueFreshness` colocated hook matching `LocalTime`'s browser-local format; verify with `mix assets.build` and component render tests in `test/secant_service_web/value_freshness_test.exs`.

## 2. NodeValues Qualifier Retention and Throttled Timestamp Propagation

- [x] 2.1 Update `SecantService.NodeValues` to record a separate `received_at` (Unix ms) on processed reports without injecting a synthetic `t` into `qualifiers`, store fresh `t` immediately in state and ETS on every timestamp refresh, suppress duplicate identical-`t` reports, keep 250 ms batching for value/error/non-`t` qualifier changes, and throttle `t`-only broadcasts via `:values_timestamp_publish_interval` (default `1_000 ms`).
- [x] 2.2 Update and expand `test/secant_service/node_values_test.exs` to verify `received_at` fallback when `t` is omitted, immediate ETS updates on `t`-only refreshes, throttled `t`-only broadcasting, unthrottled value/error changes, and identical-`t` suppression; verify with `mix test test/secant_service/node_values_test.exs`.

## 3. Dashboard Freshness Surfaces

- [x] 3.1 Update `SecantServiceWeb.Components.ParameterValueDisplay` and `SecantServiceWeb.Components.ValueDisplay` to retain `parameter_qualifiers` and `parameter_received_at` (including on `Set` `{:changed, _, _, [value, qualifiers]}` replies), read initial module `pollinterval` from ETS and handle `pollinterval_update`, render inline `"updated X s ago"` + hidden `.sc-dev-detail` (`t` & `e`) + stale styling (readonly only) on `:hero` and `:row`, and render layout-safe hover/focus details (never stale) on `:target`; verify with component tests in `test/secant_service_web/parameter_value_display_test.exs`.
- [x] 3.2 Update `SecantServiceWeb.Components.ModuleIndicator` to read and track module `pollinterval`, attach freshness metadata from `status_value` when `node_state == :initialized`, apply stale styling (`data-value-stale="true"`) when `status` is stale, and include timestamp details in its hover/focus tooltip while preserving offline/paused styling when not initialized; verify with dashboard component tests.
- [x] 3.3 Update `SecantServiceWeb.DashboardLive.Index` to forward `{module, "pollinterval"}` updates to that module's mounted `ModuleIndicator` and `ParameterValueDisplay` components, and add LiveView tests in `test/secant_service_web/live/dashboard_live_test.exs` verifying qualifier retention, stale vs fresh read-only values, non-stale writable `target`, `ModuleIndicator` staleness, and live `pollinterval` threshold updates; verify with `mix test test/secant_service_web/parameter_value_display_test.exs test/secant_service_web/live/dashboard_live_test.exs`.

## 4. System View Freshness

- [x] 4.1 Add `poll_intervals: %{}` to `SecantServiceWeb.SystemView.Context` and update `SecantServiceWeb.SystemsLive.Show` to remove `without_t/1` from `apply_batch/3`, populate `sys.poll_intervals` from initial snapshots for all matched role modules, and update `sys.poll_intervals` when `{module, "pollinterval"}` changes without requiring views to declare `pollinterval` in `reads`; update `test/secant_service_web/system_view_test.exs` and `test/secant_service_web/live/system_view_live_test.exs` and verify with `mix test test/secant_service_web/system_view_test.exs test/secant_service_web/live/system_view_live_test.exs`.
- [x] 4.2 Update `SecantServiceWeb.SystemView.Widgets` (`sv_value`, `sv_status`, `sv_svg_text`) to preserve reading freshness inside `derive/3`, apply layout-safe stale styling (`data-value-stale`) for read-only parameters and hover/focus details (including SVG `<title>`) in `:live` mode, add opt-in `freshness={true}` inline age on `sv_value`, and render static recorded timestamp/`e` details with no live ticker or live staleness in `:historical` mode; add tests in `test/secant_service_web/components/system_view_widgets_test.exs` and `test/secant_service_web/live/system_history_live_test.exs` and verify with `mix test test/secant_service_web/components/system_view_widgets_test.exs test/secant_service_web/live/system_history_live_test.exs`.

## 5. Final Verification

- [x] 5.1 Run `mix precommit` and resolve any warnings, formatting, static analysis, or test issues so the full precommit check passes.
