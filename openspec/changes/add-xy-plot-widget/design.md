# Design

## Context

See proposal.md. The relevant parts of the service as they are:

- **Readings:**
  - All readings are in the `readings` hypertable, one row per update, keyed by `parameter_id` (per session), with a `timestamp` (µs) taken from the node's `t`. The value goes in the column its datainfo picks (`Reading.Storage.column/1`): numbers in `value_float` or `value_int`, structs and tuples in `value_json` (jsonb). There is an index on `(parameter_id, timestamp)`.
  - Every update is stored, including an unchanged value.
- **Live plot data:**
  - `PlotCache` batches the node's reports, `[value, %{t: seconds}]`, for every module and parameter, as `{module, parameter, reports}`.
  - Every 3 s it broadcasts the batch. `SystemsLive.Show.handle_info({:plot_data, …})` hands each role's reports to `HistoryDB` and `Sparkline` by ids derived from the role (`Widgets.plot_id/2`, `sparkline_id/3`).
- **Widget addressing:** value widgets take `role`, `param` and a dotted member `path` (e.g. `"valves.v3"`).
- **Plot front end:**
  - Plots use ECharts 6, which is imported whole. Its hooks assume a time x-axis (`cursor.mjs`, `echarts_chart.js`).
  - `array_latest` already builds a `value` x-axis.
- **Sparkline, the closest precedent:**
  - `sv_sparkline` loads its own readings, so the view need not declare the parameter.
  - It takes `at` from `sys` in a historical view and loads again when `at` changes, one load at a time.
  - It gets live points from the page by its derived id.
- **The first user, nodebook's potentiostat:**
  - Every sample record feeds all channels with the same acquisition time.
  - `potential` and `current` publish one mean per `update_interval`, stamped with the time of the interval's last sample. With equal intervals both carry the same `t`.
  - `cycle` and `sequence` publish the latest sample of each poll batch, so their `t` is not that of the means.
  - `sequence` is the run number and restarts at 1 with every `go`.
- **Other nodes:** frappy stamps a parameter when its module announces the update, usually at its own poll. Two modules of an ordinary node (a temperature controller and a resistance bridge, a magnet supply and a magnetometer) therefore almost never share a timestamp. Exact pairing serves nodes that stamp a shared acquisition time and members of one struct; as-of pairing serves the rest.

## Goals / Non-Goals

**Goals:**

- One query shape for aligned values of several quantities, so that later uses (more `y` traces, a colour channel, recorded acquisition data as a second source) add to it instead of replacing it.
- A load's payload is bounded by the number of points drawn. Its cost grows with the run or window shown (the pairing and the series changes scan its readings through the index), never with the rest of the recording.
- The page's existing live batches are the only live data path: no new subscription and no polling.

**Non-Goals:**

- Generalising `HistoryDB` or the time-axis hooks to x–y plots. The new plot has its own component and hook, which share nothing but ECharts.
- Pairing by time bucket, and pairing array elements by index. The query's interface leaves room for both as further modes.

## Decisions

### 1. Widget, quantities and attributes

`sv_xy_plot` takes:

| Attribute | Value | Default |
| --- | --- | --- |
| `x`, `y` | a quantity (below) | required |
| `series`, `segment` | a quantity | nil |
| `pair` | `:exact` or `{:asof, ms}` (anything else pairs exactly) | `:exact` |
| `window` | seconds shown without a `segment` | 3600 |
| `x_scale`, `y_scale` | `"linear"` or `"log"` | `"linear"` |
| `height` | px | 260 |

A **quantity** is a role name (`"potential"`, meaning its `value`), `{role, param}` (`{"heater", "target"}`), or `{role, param, path}` (`{"magnetometer", "value", "field"}`), the path dotted as in the other widgets. The widget resolves each quantity in `sys.modules` to its module, parameter, path and the datainfo at the end of the path (`SecantService.PlotDB.XY.Quantity.new/3`). `sys.modules` holds only the roles the view declares, so every role a plot uses must be declared (`required`, `optional` or `commands`); an empty list of parameters is enough.

- **What it renders:** `SecantServiceWeb.Components.XYPlot` with `id = Widgets.xy_plot_id(sys, x, y)`, built with `Widgets.dom_id/3` from the `x` and `y` quantities, each written as `role.param.path`, the resolved quantities (nil where not given), the attributes above, `at` (historical) or nil (live), and the axis names and units. An axis name is the module's name, followed by the parameter when it is not `value` and by the path when there is one.
- **When it renders nothing:** if `x` or `y` is absent, or does not lead to a number (a `double`, `int` or `scaled` at the end of the path, or one index into an array of them), the widget shows the dashed "No plot" box that `sv_plot` uses.
- **`series` and `segment`** must lead to a scalar: a number, enum, bool or string. Otherwise they are ignored, as an absent one is.

It reads no declared values, so it adds nothing to the view's reads, as with `sv_sparkline`.

### 2. Aligned rows in SQL: `SecantService.PlotDB.XY.aligned/2`

`aligned(quantities, opts)` takes a list of resolved quantities, the first of them the lead, and `pair:`, `from:`, `to:` (µs, `(from, to]`), `max:` (points) and `positive:` (indices of quantities whose values must be above zero, for log axes). It returns `[[t, v1 … vn], …]` in time order, at most `max` rows. The widget passes `[y, x]`.

Each quantity's **value expression** is its column (`Reading.Storage.column/1`, `value_int` cast to `float8`), one element of an array column for a single index, or, for a member path, `(value_json #>> path)::float8` when `jsonb_typeof(value_json #> path) = 'number'` and null otherwise, so a member of another type drops the row instead of failing the cast. A `scaled` value is multiplied by its scale in SQL, before the positive filter. Two quantities of the same parameter read the same row, with no join.

**Exact pairing:** the other quantities join the lead on equal timestamps, and the join, count and stride run in one statement, so the database returns at most `max` rows (`max` is 20 000, the limit of the chart flush driver):

```sql
WITH p AS (
  SELECT l.timestamp, <lead expr> AS v1, <x expr> AS v2,
         row_number() OVER (ORDER BY l.timestamp) AS n, count(*) OVER () AS total
  FROM readings l
  JOIN readings x ON x.parameter_id = $x AND x.timestamp = l.timestamp
  WHERE l.parameter_id = $lead AND l.timestamp > $from AND l.timestamp <= $to
    AND <positive filters>
)
SELECT timestamp, v1, v2 FROM p
WHERE total <= $max OR (n - 1) % ceil(total::float / $max)::int = 0 OR n = total
ORDER BY timestamp
```

**As-of pairing:** the lead's readings in the span are counted and strided first. One pass in time order over the kept lead readings and each other quantity's readings (from the tolerance before the span on) then carries each other quantity's latest reading forward with a running `max` of `[epoch seconds, value]` arrays, and a lead row keeps it when it is no older than the tolerance. The scans come out of the index in time order (`Merge Append`), so the window needs no sort. Rows with a missing partner are dropped after thinning, which can leave fewer than `max` points; a plot does not notice. A lateral lookup per kept row was measured and rejected (see Risks).

- **Join cost:** both sides are range scans of the `(parameter_id, timestamp)` index over the same span. Duplicate rows of one timestamp (the primary key allows them) yield more than one pair, which is harmless for a plot.
- **A struct value wrapped for NUL characters** (`{"type", "json"}`) has no member at the path, so the expression is null and the row is dropped.
- **Alternatives considered:**
  - Pairing in Elixir after `Builders.fetch_param_data_in_range/3`: it transfers every reading of the span to plot 20 000 points.
  - `History.window/4`'s thinning: it keeps each parameter's first, last, lowest and highest readings per bucket on its own, so the kept timestamps of two parameters do not match.
  - Means per time bucket for both quantities: a useful third mode for two continuously polled quantities, but it averages across turning points (the vertex of a sweep) and loses quantities reported only on change. Deferred.
- **Timestamps:** points are sent as `[x, y]` only. The timestamp is kept on the server, for series assignment and live de-duplication.
- **Other sources:** a later change that records acquisition data (`get_data`) returns the same rows from its own storage, aligned by sample index. The component then picks the source; nothing in the row shape assumes readings.

### 3. Segment start: the last change of a value

`XY.segment_start(quantity, to)` returns `{start, value}`: the timestamp of the first reading of the run of equal values that is in force at `to`, and that value (which seeds the live extension, so a later report of the same value does not reset). It is nil when nothing was read up to then. Empty values (`""` and JSON null) are left out of every step, so a queue's current item that is empty while idle keeps the last item's run; the live extension skips them too. It is one statement of three indexed steps:

1. The latest reading at or before `to`, which gives the value `v` (through the quantity's value expression).
2. The latest reading at or before that one whose value `IS DISTINCT FROM v`.
3. The first reading after it, or the first reading of all when there is none.

Each step is an index walk that stops at its first row (`ORDER BY … LIMIT 1`, not `max`/`min`, which would read the parameter's whole history): step 2 scans backwards through the readings of the current run of `v`, one per update of the segment module, so it is bounded by the run's length; step 3 stops at once. The run's first reading is then the earliest reading between the change and the latest; the two bounds are scalar subqueries, known when the scan starts, so only the current run's compressed batches are read (an ascending `LIMIT 1` would decompress the whole chunk, as compressed batches are ordered newest first). On a segment parameter that changes with every one of 864 000 compressed readings, this takes about 45 ms, mostly planning; with `max`, 756 ms (`xy_bench_test.exs`).

The span loaded is `(start - 1 µs, to]` with a segment, and `(to - window, to]` without one or when the segment quantity has no reading up to `to`. `to` is the last microsecond of the millisecond `at` in a historical view and now in a live one.

### 4. Series as change points

With a `series` quantity, one more query returns the series value in force at the span's start (the latest reading at or before it). A second returns the changes inside the span, using `lag()` as `History.state_buckets` does, so the result has one row per change, not one per update.

Points are then assigned in Elixir by walking the sorted rows and changes together.

- **Names:** `"<module name> <value>"`; an enum value is named by its member (`ValueFormat.enum_name/2`), a bool as `true` or `false`.
- **Doubles:** a `double` series or segment value is a float in the load as in the live reports (`Quantity.state/2`): the database gives `to_jsonb(2.0)` back as `2`, which would otherwise make a repeated 2.0 a new segment and a new series.
- **Colours:** a series takes colour `ordinal mod 12`, its ordinal counting series in order of first appearance. The latest 12 series are drawn in their colours with legend entries. Older ones are marked `muted` and drawn in one muted theme colour without a legend entry. A new series reuses the colour of the one that just became muted, so no visible line changes colour.

**Query count per load:**

| Case | Queries |
| --- | --- |
| With segment and series | 1 (segment) + 2 (series) + 1 (rows) = 4 |
| Without either | 1 |

A live load adds the seeds of the live extension: as-of, one for the stored `x` readings from the tolerance before the newest loaded point on (at most 2 000); exact, two for the stored `x` and `y` readings after it, which have no stored partner yet. A live load's statements are not bounded by the server's clock (a node's may run ahead); only a window's start is.

All of them are indexed range scans over one run or window. The payload is at most 20 000 `[x, y]` pairs, about 0.5 MB of JSON, plus a few series names. On a week-long recording the cost depends on the run or window shown, not on the recording: a run of a day with a reading per second scans about 86 000 rows per parameter and returns at most 20 000.

### 5. Live extension through the page's batches

Once connected (the static render runs in another process), on its first `update/2` in a live view and whenever its quantities change, the component sends the page `{:sv_xy_plot, id, wants}`, where `wants` lists the `{module, parameter}` of each of its quantities. `SystemsLive.Show`:

- keeps those registrations in an assign, a new one replacing the old of the same id;
- forwards, in `handle_info({:plot_data, batch})`, the reports of the registered `{module, parameter}` pairs to each plot as one `send_update(XYPlot, id: id, reports: %{x: …, y: …, series: …, segment: …})` per batch;
- drops the registrations when it loads a node with another uuid. Plot ids contain the uuid, so the plots then mount anew and register again. A definitions reload and another view re-mount the page, which starts without registrations. A rebuild for the same uuid keeps them, since the components stay mounted and do not register again.

The component reads each report's value through the quantity's path and scale, then works through each batch in a fixed order:

1. **Segment reports, in time order.** A change of the segment value resets the plot: the component pushes a reset and keeps only what is newer.
2. **Series reports.** These advance the series in force. The component keeps the latest 100 changes of value with their times (seeded by the load with the value in force at its start and the changes in it; a report of an unchanged value adds none), and each point takes the value in force at its own time: a `y` from a slower module may come a batch after a newer change. A reload of the same plot keeps the keys of the series its rows show, of the one in force and of those that started after its newest point (their points may still be in the writer).
3. **x and y reports, merged in time order.**
   - **Live de-duplication:** reports at or before the newest loaded point were in the load and are skipped. The load's end (the server's clock) is not used, since a node's clock may lag it. Each role (`x`, `y`, `series`, `segment`) also keeps the time of its newest report applied and skips reports at or before it: the readings a load took from the writer (below) come again in the next batches. The mark is per role, since an exact pair's partner may come a batch later. The `segment` and `series` marks start at the time their value in force took it, not at the newest point: a run number stamped with a batch's latest sample (nodebook) may still be in the writer while that sample is stored.
   - **Exact:** paired by `trunc(t * 1_000_000)`, the stored timestamp, so live and loaded pairs agree. An unmatched reading waits in a small buffer (at most 2 000 per axis), which is dropped once it is older than the newest pair. The buffer covers a partner that arrives in the next batch. A live load seeds it with the stored readings after the newest loaded point (they have no stored partner, as the newest pair is always kept), whose partner the writer may still hold, and marks them as applied.
   - **As-of:** the component keeps the latest 2 000 `x` readings, seeded by each live load with the stored `x` readings from the tolerance before the newest loaded point to the load's end (a `y` the writer still holds may be older than the newest stored `x`); the writer's and the batches' `x` readings join them in time order, once each, whatever their time. Each `y` report pairs with the latest of them at or before it, when that is no older than the tolerance, so a `y` that comes a batch after a newer `x` still pairs as the query would pair it.
   - Points with a value at or below zero on a log axis are left out, as in the query.
4. **Push.** New points go to the hook as `xy-add-<id>`, by series.

A live load keeps at most half of `max` (10 000), so live points have room before the next load; once the points sent since the last load pass `max`, the component loads again (decision 2) instead of growing without bound. At a constant rate that is at most one load per 10 000 points, however long the run. A historical load keeps `max`. A live plot without a segment (or before its first reading) loads again each time its window (at least 60 s) has moved on by a tenth, so it shows between `window` and 1.1 × `window` seconds and its oldest points go in steps.

**Readings not yet stored.** The node's writer stores every 10 s, so the database lags the page's batches by up to that much: a load would miss the readings broadcast before the plot registered (on mount) and those already drawn but not yet stored (on a reload). A live load therefore first asks the writer for what it holds of the plot's parameters (`NodeDBWriter.pending/2`: buffered and in-flight rows), then queries the database. Those readings go through the live pairing right after the loaded points, ahead of the batches that came meanwhile; a reading stored between the two calls is in both and skipped by the de-duplication.

**Order on the client.** Batches that arrive while a load runs, or before the hook has announced itself (`xy-ready`), wait (at most 100, five minutes' worth) and are applied after the loaded points are pushed, so none is pushed to a hook that is not listening. The loaded points are not kept once pushed; a hook that announces itself again (its chart rebuilt) gets a fresh load. A live load that fails (the database unreachable, or the 60 s timeout) shows "Could not load the readings" and is tried again with a batch at least 10 s later, so the plot comes back by itself while the node reports; a reload that fails leaves the points shown and growing until then.

**One snapshot.** A load's statements (segment start, pairing, series, the `x` seed) run in one `REPEATABLE READ` transaction, so a write of the node's writer between two of them cannot make them disagree (a series value newer than the points, a seed `x` the points lack). The tests' sandbox shares one transaction per test, so there they run as single statements.

The pairing, series and colour bookkeeping is a pure module, `SecantServiceWeb.Components.XYPlot.Points` (`loaded/3`, `apply_batch/3`), so it is tested without a page; the component only loads, pushes and queues.

**Alternatives considered:**

- **A registration-free id derived from the roles:** the page cannot know which quantities a body rendered.
- **Re-querying on every `sys` update:** readings reach the database later than the page, and that costs a query per update.

### 6. Historical view

As `Sparkline` does:

- `at` is an assign;
- a new `at` starts a load, unless one is running, in which case the newest `at` is loaded once it ends (`start_async`), and the finished load's points are dropped unshown when `at` moved meanwhile;
- live batches are ignored;
- the page needs no change, because a historical `sys` carries `at`.

### 7. Front end: a hook of its own

`assets/js/charts/xy_chart.js` exports `XYChart`, which is registered in `app.js` next to `EChartsChart`. The element is `phx-update="ignore"` with the axis names, units and scales as data attributes.

**Events:**

- `xy-ready` (hook → component) is pushed once the chart exists.
- `xy-data-<id>` (component → hook) answers it, and is also pushed after every load. It replaces all series: `{series: [{name, colour, muted, points: [[x, y], …]}]}`.
- `xy-add-<id>` appends `{series: [{name, colour, muted, points}]}`, creating a series it does not have yet and updating `muted` on those it has.
- `xy-reset-<id>` empties the chart.

**Chart:** ECharts `line` series with `showSymbol: false` and `sampling: false`. Each axis is `type: "value"` with `scale: true`, or `type: "log"`, named `"<axis name> [<unit>]"`. The legend lists the series that are not muted, when there is more than one. A crosshair's axis labels show `x` and `y` under the cursor (the lines draw no symbols, so an item tooltip has nothing to show). `dataZoom` is inside, by value, and live points replace only the series (`replaceMerge`), so the series hidden in the legend stay while points come. The inside zoom settles its window in percent, which a merged option by value would drop and growing data would shift, so each redraw passes the zoomed axes' current value window (`startValue`/`endValue`) back in. A live plot's reload (past `max`, or its window moved on) comes with `keep` and is drawn the same way, and its series keep their keys and colours (the component carries the ordinals over, within one segment value); other new data or a reset starts the view afresh. Twelve colours: the page palette without its grey, and five more. The server gives each series a key (its ordinal) besides its name, and the hook tells series apart by the key: two `double` values whose names read the same stay two lines. Redraws are throttled to one per animation frame, like `ChartFlushDriver`.

Waiting for `xy-ready` avoids losing a push sent before the hook mounted. The existing plots solve the same problem with `request-chart-data`.

### 8. Sample view and tests

`test/support/systems/` gets a small x–y system and a view with several `sv_xy_plot`s. Modules: `x` and `y` (numbers, stamped alike), `series` (an enum), `segment` (an int), `loop` (a struct with members `field` and `moment`), and `setpoint` (a module whose `target` serves as an as-of `x`).

**Tests:**

- **Unit tests of the queries** (`DataCase`):
  - exact pairs only at equal timestamps, and two members of one struct from one row;
  - as-of pairs within the tolerance, none beyond it, with partners from before the span;
  - the stride keeps the first and last points and at most `max`, in both modes;
  - the positive filter for log axes;
  - three quantities, to keep the interface n-ary;
  - the segment start with and without an earlier change, and on a struct member;
  - series change points and the value in force at the start.
- **Component tests:**
  - live pairing across two batches, exact and as-of;
  - a segment change resets the plot;
  - series names for enums, and muting beyond 12 series;
  - historical reload on a new `at`.
- **Live view test:** the page registers the plot and forwards only its quantities' reports.

## Risks / Trade-offs

- **Nodes whose two quantities are stamped differently, with exact pairing** → Nothing is plotted, and the widget says so ("no paired readings"), so the cause is visible instead of a misleading plot. The guide points to as-of pairing for such nodes.
- **As-of pairing plots values that were not measured at the same instant** → The tolerance bounds how far apart they are, and it is the view author's choice; exact stays the default.
- **nodebook: exact pairing depends on equal `update_interval`s of `potential` and `current`** → With different intervals the means fall at different times and nothing pairs. Worth a note in nodebook's channel documentation.
- **nodebook: `_timestamp` clamps to `min(start + t, time.time())`, and each channel calls `time.time()` itself** → A clamped point (acquisition time ahead of the host clock) gets different timestamps in the two channels and drops out of an exact plot. This only happens when the instrument's clock runs ahead of the host's.
- **Series values at cycle boundaries come from `cycle` readings with their own timestamps (nodebook stamps the latest sample per poll batch)** → A point recorded just after a cycle change, but before the `cycle` reading that reports it, is drawn in the previous cycle's line. The error is at most one poll interval of points per boundary. A node that stamps `cycle` like the means removes it, and recorded acquisition data (a later change) removes it for finished runs.
- **A segment needs a value that changes at every new segment** → `sequence` restarts at 1 with every `go`, so two consecutive acquisitions of a single run each look like one segment. This only matters when the previous acquisition ended in run 1. See Open Questions.
- **A stale registration after a component left the page** → `send_update` to a missing component is dropped with a warning. Registrations are dropped when a node with another uuid loads (plot ids contain the uuid), and a definitions reload or another view re-mounts the page, so this cannot accumulate.
- **Planner statistics lag behind a new session** → A session's parameters are new to the statistics of `readings` until it is analysed again; the planner then takes them for a row or two and joins in a nested loop, which took 5 s for 8 000 pairs of an uncompressed live run (over 60 s for 40 000). `XY.aligned/2` runs its statement with `SET LOCAL enable_nestloop = off` in a transaction (which takes the 60 s timeout; a query's own timeout does not apply inside one), and the as-of count is a scalar subquery (evaluated once): 10 ms exact and 16 ms as-of for the same 8 000 pairs, and the compressed-day bench unchanged. A test loads 8 000 pairs without statistics.
- **The run's first points may lie before the segment's first reading** → If a node stamps the segment value later than the samples of the same poll (nodebook stamps `sequence` with a batch's latest sample), the first poll interval of a run falls before the start the plot uses. As for the series boundaries below, a node that stamps the segment like the means removes it.
- **Large runs make the pair query scan many rows** → Measured on a compressed day of 10 Hz readings (864 000 rows per parameter, PostgreSQL 18.7 with TimescaleDB, `xy_bench_test.exs`), a load of the whole day thinned to 20 000 rows takes about 0.7 s exact (5 500 buffers; a merge join of the two columnar scans, then the numbering windows) and 0.95 s as-of (8 300 buffers). The rows never leave the database, and no index or limit is needed. As-of was first written as a lateral lookup per kept lead row: 4.5 s and 172 000 buffers, because every lookup decompressed a batch again. It is now one merged pass: the lead is thinned first (a count, then every n-th row), and a running max of `[epoch seconds, value]` arrays (float8, not numeric) carries the other quantities' latest readings forward. A lead row without a partner is dropped after thinning, so an as-of load can hold fewer than the maximum.

## Migration Plan

No database migration and no change to recording. The widget is new, and no existing view changes. Rolling back removes the widget; a view using it then fails to compile in the definitions load, and the previous definitions stay in effect, as for any missing function.

## Open Questions

- Whether nodebook should publish `sequence` = 0 when a new acquisition clears its channels, so that a new `go` always starts a new segment. That is a nodebook change, and it does not affect this design.
