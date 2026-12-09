# Tasks

## 1. Queries (`SecantService.PlotDB.XY`)

- [x] 1.1 Add `XY.aligned/2` with exact pairing and the in-SQL stride (design decision 2): a list of quantities with the lead first, each value from its column (`Reading.Storage.column/1`) or a struct member path, `scaled` values multiplied by their scale, and the positive filter for log axes; verify `DataCase` tests: pairs only at equal timestamps, a reading without a partner left out, two members of one struct from one row, at most `max` rows with the first and last kept, an int `x` and a float `y`, three quantities, and the positive filter
- [x] 1.2 Add as-of pairing to `XY.aligned/2` (stride the lead first, then one merged pass in time order carrying each other quantity's latest reading forward within the tolerance); verify tests: a partner within the tolerance, none beyond it, a partner read before the span starts, and at most `max` rows
- [x] 1.3 Add `XY.segment_start/2` (design decision 3); verify tests: a run of equal values with an earlier change, without one (the first reading), nothing read up to `to` (nil), unchanged repeats of the value not starting a new segment, and a segment on a struct member
- [x] 1.4 Add the series query: the value in force at the span's start and the changes inside it (design decision 4); verify tests with repeated equal readings (one change point each) and with no reading before the span
- [x] 1.5 Measure the exact and as-of queries on a session of 864 000 readings per parameter in a compressed chunk (test database, generated rows); record the times and plans in design.md, and add an index or limit only if one exceeds a second

## 2. Component and widget

- [x] 2.1 Add a sample x–y system and view to `test/support/systems/` (modules `x`, `y`, `series` as an enum, `segment`, `loop` as a struct with `field` and `moment`, and `setpoint` with a `target`; one `sv_xy_plot` per case: exact, struct members, as-of against `target`, log axis); verify it loads with the other test definitions and its page renders live and historical
- [x] 2.2 Add `Widgets.sv_xy_plot/1` with the quantity forms and attributes of design decision 1, `Widgets.xy_plot_id/3`, and `SecantServiceWeb.Components.XYPlot` loading through the queries (design decisions 2 to 4), with the "No plot" box for an absent or non-numeric `x`/`y` and the "no paired readings" text; verify component tests: a load sends one `xy-data` with series named "<module> <value>" (enum members by name), absent optional quantities are ignored, a view without `x` still renders, and a `y` path to a string shows "No plot"
- [x] 2.3 Series colours and muting: colour by ordinal mod 12, series older than the latest 12 muted; verify a component test with 30 series
- [x] 2.4 Historical: `at` as an assign, one load at a time, the newest `at` loaded after a running load (design decision 6); verify a component test that two quick `at` changes end with the data of the second, and that without a segment the span is the window ending at `at`

## 3. Live extension

- [x] 3.1 Register the plot with the page and forward batches in `SystemsLive.Show` (design decision 5), dropping registrations when a node with another uuid loads; verify a live view test that a `{:plot_data, batch}` reaches the component with the reports of its quantities' `{module, parameter}` pairs only, including a parameter other than `value`
- [x] 3.2 Pair live reports (exact by µs timestamp with a buffer for partners in the next batch; as-of against the latest `x`, seeded by the load), read members by path, drop non-positive values on log axes, advance the series, reset on a segment change, and load again past `max`; verify component tests for each, including a pair split across two batches, an as-of partner from the load, and a segment change in the middle of a batch

## 4. Front end

- [x] 4.1 Add `assets/js/charts/xy_chart.js` (`XYChart`, design decision 7) and register it in `app.js`; verify `mix assets.build` succeeds and, in the browser on the sample view with a dev node or a test node, that the plot draws, extends live, shows one coloured line per series with a legend, mutes older series, draws a log axis, and resets on a segment change
- [x] 4.2 Verify in the browser against nodebook's simulated potentiostat with a local secant-systems view using `x: "potential", y: "current", series: "cycle", segment: "sequence"` that a CV run draws one line per cycle and starts afresh with the next run, and that a recorded session shows the run at the chosen time

## 5. Documentation and checks

- [x] 5.1 Add `sv_xy_plot` to the widget table of `guides/system-views.md` and the `Widgets` moduledoc: the quantity forms, when to use exact and when as-of pairing (and that ordinary frappy modules are stamped at their own polls), what `series`, `segment` and `window` do, and log axes; verify `mix docs` builds without warnings
- [x] 5.2 Run `mix precommit` and fix what it reports; verify it passes

## Workflow follow-up

- In secant-systems, use the widget in the potentiostat channel view once this change is merged and the lock is bumped.
- Suggest to nodebook: stamp `cycle` and `sequence` like the mean channels, publish `sequence` = 0 when an acquisition clears its channels, and document that exact pairing of `potential` and `current` needs equal `update_interval`s (design.md, Risks and Open Questions).
- A separate change records acquisition data (`get_data`) and adds it as a second source of aligned rows for this widget.
