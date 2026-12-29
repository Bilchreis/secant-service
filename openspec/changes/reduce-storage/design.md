# Design

## Context

See proposal.md for where the 46 GB are. Three independent investigations measured the options on samples of that data in throwaway TimescaleDB 2.32.1 containers; "measured" below refers to them.

Constraints:

- Two different values of a parameter with the same timestamp are both kept, ordered by `id` (`Reading`'s moduledoc). History, trends, x–y, activity, CSV export and the aggregates rely on that order.
- Nodes resend values with their original, possibly very old, timestamps when they are activated. So writes into compressed chunks are normal, not an exception.
- The aggregates' refresh policies cover the whole range, so late readings and deletes reach old, compressed buckets.
- Only scalar numbers (`History`) and the status code (`Activity`) are read from the aggregates today. Array traces are read from `readings` and stop at 100 elements (`Traces`).

## Goals / Non-Goals

**Goals:**

- The size of the data waiting to be compressed is bounded by about a day, for readings and aggregates.
- Everything is applied in place: no table is copied, no reading or sample is lost.
- No plot gets another query or a larger payload.

**Non-Goals:**

- The smallest possible size. Options that save little for many changed queries are left out (see proposal.md, "Out of scope").

## Decisions

### 1. Daily chunks for `readings`, compressed 2 hours after they end

The policy becomes `after => 2 hours, schedule_interval => 1 hour`. Uncompressed data then spans 2 to 27 hours instead of 24 to 60. On the development database that is an estimated 10–12 GB of 17.

*Alternative: 6-hour chunks.* They would hold the uncompressed part under 9 hours, but four times as many chunks: over four weeks of one reading per hour and parameter, planning an unbounded latest-value query took 20.6 ms instead of 6.1 ms and the compressed size was 41 MB instead of 17 MB (measured). Recordings run for weeks and archives for years. The interval can be changed later for new chunks with one statement, so the choice is not final.

### 2. One index: `PRIMARY KEY (parameter_id, timestamp, id)`

It serves every query the `(parameter_id, timestamp)` index served, including the cascade from `parameters`. Nothing looks a reading up by `id` alone: `History.picked_readings` joins on `id`, but within one parameter and window, from a hashed list.

Measured: up to 23 % less uncompressed space, depending on insert order (in one of the tests nothing), and inserts of late readings into compressed chunks 5 to 6 times faster, because the uniqueness check can use the segment column. `parameter_id` becomes part of the Ash primary key, declared before `timestamp` and `id` so that a generated migration keeps the order. The old indexes are freed when the migration commits, so the disk needs room for the new one until then.

*Alternative: replacing `id` by a per-timestamp sequence.* It saved 3–33 % of compressed size depending on the sample, but the writer would have to allocate the sequence safely across restarts and out-of-order repeats, and every tie-break would change. Not worth it now.

### 3. Qualifiers: one nullable JSON column

- `Storage.to_row/4` stores NULL when nothing but `t` was sent. `Storage.qualifiers/1` returns `%{}` for NULL and for the `{}` of older rows, so those rows are not rewritten (they take 18 MB in 34 compressed chunks).
- Qualifier names are made strings first, at every depth. The client turns names that exist as atoms into atoms, so without this the same qualifiers could differ between runs, a NUL or `$json` in an atom name would be missed, and `__struct__` would make a map look like an Elixir struct and crash the writer.
- Postgres `jsonb` cannot hold a NUL character, so such qualifiers are kept as JSON text under one key. That key was `_json`, a legal custom qualifier. It becomes `$json`, which no SECoP name can be, and qualifiers that contain that key themselves are wrapped as well. So no name is reserved. A row wrapped by an earlier version reads back as one qualifier `_json` holding the text; the development database has none.
- The fingerprint in `NodeDBWriter` gains the qualifiers as they read back: unwrapped, with string names, and empty for NULL and `{}` alike. They are compared only once time and value match. A float so large that `jsonb` returns it as an integer (`1.0e23`) counts as changed after a restart, as in `value_json` today. `latest_readings/2` already returns whole rows, so seeding it after a restart needs no other query. The writer's buffer weight counts qualifiers too, at every depth, since they can be of any size.
- A buffer over its limit is written at once, and readings are dropped only if that is not possible (a write is in flight or failing). The newest reading is always kept, even if it is over the limit alone, and written as soon as the write in flight is done. Today the writer drops first, so one huge qualifier would discard the readings buffered before it, with a healthy database.
- `SystemView.History.processed/2` merges the recorded qualifiers into the report it rebuilds. `t` still comes from the timestamp.

*Alternative: the column type `json`,* which accepts escaped NULs, so no wrapper is needed. Rejected: extracting `e` in SQL later could then fail on a row with a NUL in another qualifier, and it needs a new column on a compressed hypertable.

*Alternative: a `float8` column for `e`.* Compressed it was between 16 % larger and 6 % smaller than JSON (measured, synthetic values), and `e` may be structured.

### 4. Element aggregates only for a declared `maxlen` up to 100

The limit is that of the plots (`Traces`). It goes by the datainfo, not by each reading's length: a parameter then either has element aggregates or not, and a bucket never summarises only its shorter readings. `maxlen` comes from the node, so the SQL uses it only when it is a JSON number, compares it as `numeric` and wants it between 0 and 100 (in nested `CASE`s, since `AND` may be evaluated in any order, and a `matrix` has an array there); one bad description must not stop the refresh for everyone. `PlotDB.Aggregates` applies the same rule. SECoP requires `maxlen`, and every array in the development database declares it.

The limit applies in all four 1-minute views, the member function included. The 1-hour views follow. `Aggregates.states/4` answers `:not_aggregated` for an enum or bool array over the limit; `numbers/4` still returns the length.

*Alternative: no elements at all.* Nothing reads them yet, and it would remove more rows. But `add-plot-envelope-bands` left array and struct plots reading from the aggregates to a follow-up, and those plots draw up to 100 elements.

*Alternative: keeping every element.* A single 3600-element spectrum writes 3601 rows per minute that nothing reads. If a plot of spectra ever needs them, dropping the limit and rebuilding the views is possible, since the readings stay.

### 5. Aggregate results as plain columns

`lo`, `hi`, `first_key` and `last_key` are arrays of three float8, 48 bytes each. The query keeps selecting by them, `id` included, so ties go the same way as today, but stores only the results: `lo`, `lo_us`, `hi`, `hi_us`, `first`, `first_us`, `last`, `last_us`, with times as `bigint` microseconds. The `id` is not needed once a bucket is reduced, because buckets of a rollup do not share timestamps. The hourly view and the reader rebuild the keys from the columns: `min([lo, lo_us])`, `max([hi, -hi_us])` (negated, so the earliest of equal maxima wins), `min([first_us, first])` and `max([last_us, last])`.

Measured on real continuous aggregates over the same readings: 45 % smaller uncompressed, 34 % compressed (with the order `bucket, idx`), the same refresh time, and the same results in all of 750 810 minute and 25 027 hour rows, apart from the last digits of hourly sums, which depend on the order of addition. Plots still run one query per kind and window, with the same number of rows.

### 6. Chunks and compression of the aggregates

| View | Chunk | Compressed after | Checked every |
|---|---|---|---|
| all `*_1m` | 1 day | 6 hours | 1 hour |
| `reading_numbers_1h` | 10 days | 1 day | 6 hours |
| other `*_1h` | 10 days | never | – |

Compressed views are segmented by `parameter_id` and ordered by `bucket` and then their other keys except the state (`idx`, or `member, idx`).

The intervals are set explicitly on every view: a view takes ten times its source's interval by default, and a view on a view inherits it. The other hourly views hold under 50 MB, and compressing such sparse chunks made them larger (measured).

### 7. Acquisition samples: byte shuffle and zstd in the application

`data` holds the samples with their bytes regrouped by position within the element (all first bytes, then all second bytes, …), compressed with OTP's `:zstd` at level 3. A new column `encoding` says so: `raw` (the default, and every existing row) or `shuffle_zstd`. When the result is not smaller, the samples are stored `raw`. Storing a channel again replaces `encoding` together with `data` (it belongs in the action's `upsert_fields`). The column stays `STORAGE EXTERNAL`, so Postgres doesn't try to compress it again.

Measured on a 9-channel cycle of 4.2 million samples each: 23 % of the raw size. For one channel (32 MB) writing takes about 0.5 s more and a full read 0.25–0.6 s more, on top of about 0.8 s to turn it into numbers. A full read happens only when zooming into a single long cycle. Writing runs in the recorder's own process.

*Alternative: `STORAGE EXTENDED` with lz4,* one line of DDL. It reached 44 %, but only through channels that are nearly constant here; the noisy ones and `t` stayed at 96–100 %. `t` is part of every recording and shrinks more than 100 times when shuffled.

The moduledoc's reason for storing raw bytes, reading a slice with `substring`, is not used anywhere.

### 8. No thinned copy at stride 1

`thin` is NULL when `thin_stride` is 1. In a session of short cycles the copy would otherwise be larger than the compressed samples. A channel with more than one dimension keeps `thin_stride` NULL, so it is never read in full by accident. The reader selects, in the same single query, `data` for rows with stride 1 and `thin` for the others, so a batch never loads the full samples of a long channel, and older rows with both work too. At stride 1 a channel has at most 20 000 samples, so the payload stays as it is. Numbers from stride-1 rows are converted to floats, as the thinned copy's are.

`byte_size` counts the stored bytes, since it feeds the session's disk size.

## Risks / Trade-offs

- [A late reading makes the refresh rewrite rows in a compressed aggregate chunk, which bloats it until it is compressed again] → The policies recompress such chunks at their next run, now hourly. The array limit removes most of the rows. Measured: one late reading of one parameter grew a compressed day of 300 scalar parameters from 39 MB to 124 MB in 0.7 s, until the next compression.
- [Nodes with old timestamps touch old chunks on every activation, so compression runs more often] → Only chunks with new rows are recompressed; the faster late inserts more than make up for it.
- [Adding the primary key checks and locks the whole hypertable] → Tested in place on compressed chunks. It runs while the application is stopped, as every migration does here. TimescaleDB's own refresh and compression jobs keep running and can hold it up, or in the worst case make it fail with a deadlock; each migration is one transaction, so it can simply be run again.
- [The aggregates are empty after the migration until the policies have filled them] → Plots fall back to reading `readings`, as they do for a view that was never refreshed. A long recording's plots are slower until then.
- [A qualifier that changes on every resend, a counter say, records a resent value again after each reconnect] → That is what the node sent; at most one reading per parameter and reconnect.
- [The figures come from one development database, largely simulated nodes] → The savings differ elsewhere; the decisions don't depend on the exact ratios.

## Migration Plan

Three pull requests, each deployable on its own, in this order:

1. `readings`: new primary key, dropped index, new policy; qualifiers.
2. Aggregates: drop all eight views and the member function, create them in the new form. Policies fill them.
3. Acquisition data: add `encoding` with default `raw`.

Rolling back 1 and 2 runs the reverse statements (the aggregates are rebuilt again). Rolling back 3 is in effect only possible before the first cycle is recorded with it: its `down` refuses while a row is encoded, since the older code would read compressed bytes as samples, or while a short channel lacks its thinned copy, since the older code would leave it out of plots.
