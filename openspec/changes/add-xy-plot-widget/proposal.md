# Proposal

## Why

Many lab measurements are read as one quantity against another, not as two traces over time: a cyclic voltammogram (current against potential), a hysteresis loop (magnetisation against field), resistance against temperature during a sweep, pressure against flow, or any reading against a setpoint ramp. A system view can only show a module's plot over time (`sv_plot`), and the plot pipeline (`PlotDB`, `HistoryDB`, the ECharts hook) draws one module per plot with a time x-axis.

The first user is secant-systems' potentiostat channel view, which needs current (y) against potential (x) for the run in progress, one colour per cycle, live and in recorded sessions. The widget is built for the general case, so that the next instrument's x–y plot needs no new widget.

## What Changes

- A new widget `sv_xy_plot` in `SecantServiceWeb.SystemView.Widgets`. It plots one numeric quantity (`y`) against another (`x`). Each quantity is a role, optionally with a parameter (default `value`) and a member path, as the other widgets address values. `x` and `y` may be two members of one parameter.
- **Pairing (`pair`):** how readings of `x` and `y` become points.
  - `exact` (the default): readings with the same timestamp, as a node stamps quantities it measured together, or as two members of one struct always are.
  - As-of with a tolerance: each reading of `y` with the latest reading of `x` at or before it, if that is no older than the tolerance. This serves quantities polled separately, and plots against a setpoint that is reported only when it changes.
- **Optional attributes:**
  - `series`: a quantity whose value at each point picks the point's line and colour, e.g. `cycle`, with a legend. Enum values are named by their member. The latest 12 series get their own colours; older ones are drawn muted, without a legend entry.
  - `segment`: a quantity whose latest change of value starts the plot. With `sequence` (the run number), the plot shows only the run in progress and starts afresh when the next run begins.
  - `window`: without a segment, how much time the plot shows, ending at the shown time (default 1 h).
  - `x_scale` and `y_scale`: `linear` (default) or `log`.
- **Live view:** the plot extends with the node's new readings, through the page's existing batched plot updates.
- **Recorded session:** the plot shows the segment (or window) in force at the chosen time, up to that time, and reloads when the time changes, as sparklines do.
- **Its own data:** the widget loads its readings itself, so the view need not declare the parameters. Large plots are thinned to a fixed number of points.
- **A query that aligns quantities:** a `PlotDB` module returns rows of aligned values (`[t, v1 … vn]`) for a list of quantities, a pairing mode and a time span. The widget maps two of its columns to `x` and `y`. More traces, a colour channel, or another source of aligned data (such as recorded acquisition data) can later use the same query shape.
- **Front end:** a new ECharts hook draws it, with value axes labelled with each quantity's name and unit.
- **Guide:** `guides/system-views.md` lists the widget.

Out of scope:

- Pairing by time bucket (means of both quantities per bucket).
- Several `y` traces against one `x`, colour by a continuous value, 3-D plots, and axes computed from other quantities (such as a Nyquist plot from magnitude and phase).
- Overlaying several runs or segments, choosing runs, and comparing them.
- Array parameters and pairing array elements by index, `target` lines, and recording-gap bands.
- Recording acquisition data (`get_data`) and plotting it. That is a separate change; the aligned-rows query is shaped so it can become a second source.
- An x–y plot on dashboard cards or in the data browser's module plot (a role-definition x–y plot).
- Exporting data, and zoom that survives a reload.
- Any database migration or change to recording.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `system-view-widgets`: adds a widget that plots one quantity against another, paired exactly or as-of, optionally per series, limited to the latest segment or a window, on linear or log axes, live and recorded.

## Impact

- `lib/secant_service_web/system_view/widgets.ex`: `sv_xy_plot/1` and its component id.
- **New query module** `SecantService.PlotDB.XY`: aligned rows for a list of quantities (exact and as-of pairing, thinning), the start of the latest segment, and series change points.
- **New component** `SecantServiceWeb.Components.XYPlot` (LiveComponent): loading, series assignment and live extension.
- `lib/secant_service_web/live/systems_live/show.ex`: forwards plot batches to the x–y plots registered with the page.
- `assets/js/charts/xy_chart.js` and its registration in `assets/js/app.js`.
- `guides/system-views.md`, and the widget table in the `Widgets` moduledoc.
- `test/support/systems/` (a sample view), and query, component and live tests.
- **Follow-up in secant-systems:** the potentiostat channel view uses it, with `x` = `potential`, `y` = `current`, `series` = `cycle` and `segment` = `sequence`.
