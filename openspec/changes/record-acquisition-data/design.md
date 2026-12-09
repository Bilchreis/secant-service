# Design

## Context

See proposal.md (Why) and the specs (`acquisition-recording`, `acquisition-cycle-browser`) for
the required behaviour. Current state that shapes the approach:

- `SecantService.Acquisition` already finds controllers (`controller?/1`) and their channels
  (`channels/2`, from the `acquisition_channels` custom property). Nothing calls `get_data`.
- Each live session runs `SecantService.NodeServices` (`rest_for_one`): `NodeValues`,
  `PlotCache`, `NodeDBWriter`, `RecordingTracker`. Value updates arrive over PubSub
  (`Topics.value_update/1`) as `{:value_update, module, param, [value, qualifiers]}`. Status
  values are `[code, text]`, and the qualifier `t` is the node's timestamp. On reactivation, the
  node resends current values with their original timestamps.
- `RecordingTracker` already knows when recording is possible (`:initialized`, `active`,
  matching uuid) from `state_change`/`conn_state` messages, and writes rows by upsert in one
  linked task at a time.
- secant_client: `NodeStatem.execute_command/4` uses a fixed compile-time `@call_timeout` of
  5 s, enforced by a timer inside the statem, so a caller can't wait longer. `stale_reply_ttl`
  uses the same value. This change leaves secant_client as it is. `Parser.done/3` logs the full reply at debug
  level and sends it to the statem only. It is not broadcast as a value update, so the reply
  never becomes a reading.
- SECoP status codes: BUSY is 300–399, and its Preparing sub-state is x4x. PREPARED is 150,
  WARN_PREPARED 250 and ERROR_PREPARED 450. `hold` leaves the controller PREPARED. There is no
  HELD code.
- nodebook: `get_data` returns `ArrayOf(FloatRange/IntRange)`, buffers hold up to 1 000 000
  points (100 000 by default) and drop the oldest when full, `_release` flushes before
  IDLE/ERROR, and `go` clears the buffers.
- On the wire (sim_potentiostat on nodebook eb8a0c4 with frappy 0.20.8), the command is
  `_get_data`: frappy doesn't know `get_data` yet and gives it the custom-name prefix. Its
  result declares `maxlen` 1 000 000 (`MAX_POINTS`) whatever the channel's `max_points` is,
  and `max_points` isn't in the description. `acquisition_channels` is exported under its
  SECoP name.

## Goals / Non-Goals

**Goals:**
- Value recording, recording spans and live plots behave exactly as before. A recorder
  failure restarts only the recorder.
- A cycle's data is fetched at most once, and never from a buffer that a later `go` has
  already cleared and refilled.
- The storage format is the same for `ArrayOf` and `matrix`, so nodebook's later switch needs
  no migration.
- Slices of a long channel can be read cheaply later (`substring` on the bytea).

**Non-Goals:**
- Decoding N-dimensional matrices for display. They are stored raw, without a thinned copy.
- Downsampling by envelope (min/max). Thinning is plain index striding, so channels stay
  paired by index.

## Decisions

### 1. A new per-session process, `SecantService.AcquisitionRecorder`

The recorder is the last child of `NodeServices`, after `RecordingTracker`. With
`rest_for_one`, a crash of the recorder restarts only the recorder, and the tracker's
recording span stays open. It also stops first, so it can't delay the tracker's final close.
The recorder only exists for nodes with at least one recordable channel. Otherwise
`init/1` returns `:ignore`. Since the recorder only runs inside `NodeServices`, sessions
opened from the database never fetch.

*Alternatives:* extending `NodeDBWriter` or `RecordingTracker`. Rejected: both have
carefully bounded latency and stop budgets, and a 20 MB fetch in either would break them.

### 2. Detection: `SecantService.Acquisition.recordable_channels/2`

Add `recordable_channels/2` next to `channels/2`. It returns
`[%{controller, role, channel, command, kind: :matrix | {:array, :f8 | :i8}, result_datainfo, unit}]`.
A channel qualifies when it has the AcquisitionChannel interface class and a `get_data`
command with no argument whose `result` datainfo is a `matrix`, or an `array` whose members
are `double` or `int`. A `_get_data` command counts too, and `get_data` wins when both
exist. The command name found is stored in the entry (`command`) and used for the fetch, so
nodebook works now and keeps working once frappy exports `get_data`, without a migration. The unit comes from the array members' `unit`. A matrix has no unit in
its datainfo, so its unit comes from the channel's `value` parameter. `value` is a reduction of
the same quantity, so this is a best guess, and it is stored as such.

### 3. Cycle state machine, per controller

The recorder subscribes to the node's value updates and reacts only to `status` of
controllers with recordable channels. Each status is classified as follows:
`busy?` means the code is in 300–399. `preparing?` means 340–349. `prepared?` means the tens
digit is 5 within the 100, 200 or 400 group.

| open cycle? | new status | action |
|---|---|---|
| no | BUSY, not preparing | open cycle at the reading's `t` |
| no | anything else | nothing |
| yes | BUSY or prepared | nothing (hold/continue) |
| yes | anything else | close at `t` with code and text → fetch |

Times are the status reading's `t` qualifier (the node clock, like the readings), falling back
to server time when it is missing. A repeated status with an unchanged code is ignored.

### 4. Fetching

- One linked task per controller fetch. Inside it, channels are fetched one after another,
  so only one large JSON reply is decoded at a time. Each reply is packed into a binary at
  once; the task holds the packed channels (8 bytes per point, plus the thinned copy) until
  the supersede guard below allows storing, then stores them. The recorder process never
  blocks.
- A fetch task that crashes finishes its cycle as `:done` and incomplete, rather than
  retrying forever.
- Calls go through `SecantClient.NodeStatem.execute_command(node_id, channel, command)`
  (`command` is `get_data` or `_get_data`, from Decision 2),
  with the client's 5 s command timeout. A reply that doesn't arrive in time is
  `{:error, :timeout}`, handled like any other failed attempt.
- A fetch starts only when recording is possible: the node is `:initialized` and `active`,
  under this session's uuid. The recorder tracks this the way `RecordingTracker` does. If
  recording isn't possible, the cycle stays `:pending` until it is (this is the catch-up path).
- A failed channel (timeout or error reply) is retried twice, after 5 s and 30 s, as long as
  the controller has not gone BUSY again.
- **Supersede guard:** the parser broadcasts value updates directly to subscribers before it
  hands a `done` reply to the statem, so on one BEAM node a BUSY status that the node sent
  before its reply is already in the recorder's mailbox before the task's result arrives. If
  the controller opened a new cycle after the closed one ended and before the fetch result is
  handled, the result is discarded and the old cycle is marked incomplete (spec: "Next cycle
  already running"). The task asks before storing (`{:may_store, task, cycle_id}`), so
  nothing of a superseded cycle is written. A task not yet allowed to store is stopped as soon
  as the new cycle starts, so no `get_data` or retry reaches the node during it. A task
  already storing fetched everything before the new cycle and finishes.
- A disconnect stops a fetch that is still talking to the node; its cycle stays pending for a
  catch-up. A fetch that is storing needs only the database and finishes.
- **Late replies:** a timed-out request keeps its place in the client for 5 s, so its late
  answer is dropped. A retry may still receive the previous attempt's late answer, since SECoP
  replies carry no request id. For `get_data` that is harmless: the buffer hasn't changed, and
  the supersede guard still discards data after a new `go`.
- Each channel fetch emits `[:secant_service, :acquisition_recorder, :fetch]` with
  `duration` and `bytes` measurements and metadata `equipment_id`, `channel` and `result`
  (`:ok`, `:timeout`, `:error`). This shows real reply times, so a later decision on the
  timeout rests on data.
- The fetch is injectable via app env (`:acquisition_get_data`) for tests, following
  `:record_span` and `:insert_readings`.

**On the command timeout:** deferred until measured (task group 1). The client's 5 s limit
stays. If a full buffer's reply takes too long, the follow-up is a per-request timeout in
secant_client (`execute_command/5` with `timeout:`, the stale-reply time following it), used
only by the recorder. Raising `config :secant_client, call_timeout:` was rejected: it is
global, so UI commands to a hung node would wait as long, and late replies would be matched
for as long. secant_client's `Parser.done/3` logs the full reply at debug level. That is only
evaluated when debug logging is on, so it doesn't matter in production, and it is left for
that follow-up.

### 5. Decoding and normalising: `SecantService.AcquisitionData.Decode`

- **matrix:** the value must be `%{"len" => [..], "blob" => b64}`. Its length must match
  `names`, and each `len` must be ≤ `maxlen`. The decoded blob must have exactly
  `product(len) * element_size` bytes. It is stored raw with its `elementtype`. This shares its
  checks with `NodeControl.validate_matrix/2`, whose checks move into the decode module, so the
  two can't drift.
- **array:** every member must be a number (an integer for `"<i8"`, within int64). The values
  are packed as `<<x::float-little-64>>` or `<<x::signed-little-64>>`, with `len = [length]`.
  The datainfo snapshot is the command's `result` datainfo as described, so later readers know
  the array origin.
- **truncated:** `hd(len) >= hd(maxlen)` (`maxlen` for arrays). For a matrix, any dimension at
  its `maxlen` counts as truncated. Only the declared `maxlen` is used. nodebook declares
  `MAX_POINTS` rather than the channel's `max_points`, so its cycles are only marked truncated
  once that is fixed in nodebook (a follow-up, see tasks). A heuristic on the `t` channel
  (first sample well after 0) was rejected, because SECoP doesn't say that `t` counts from
  the cycle start.
- **thin copy (1-D only):** `stride = max(1, ceil(n / 20_000))`, keeping indices 0, stride,
  2·stride and so on, always as `"<f8"`. The stride depends only on `n`, so equally long
  channels are thinned at the same indices without coordination. Envelope bands were rejected,
  because min and max at different indices would break x–y pairing.

### 6. Storage: two Ash resources in `SecantService.SecNodes`, plain tables

`AcquisitionCycle` (`acquisition_cycles`):
- `id` uuid (generated by the recorder, written by upsert like recording spans, so a retried
  write is idempotent), `sec_node_id` (references `sec_nodes.uuid`, `on_delete: :delete`),
  `controller` (module name string).
- `started_at`, `ended_at` (nil while open), `end_status_code`, `end_status_text`.
- `state` (`:open | :pending | :done`).
- `complete`, `truncated` and `catch_up` (booleans, default false).
- `sample_count` (nil unless aligned), `data_bytes` (sum of the channel rows), and
  timestamps.
- Indexes: `[sec_node_id, started_at]`, and a partial unique index on
  `[sec_node_id, controller] WHERE state = 'open'` (at most one open cycle per controller).
- Actions: `:record` (an upsert that never changes a `:done` row), and the reads
  `:for_session` (keyset pagination, newest first, aggregates for channel roles) and
  `:unfinished_for_session`.

`AcquisitionChannelData` (`acquisition_channel_data`):
- `id`, `cycle_id` (references cycles, `on_delete: :delete`), `role`, `channel`.
- `datainfo` (map), `elementtype`, `len` (`{:array, :integer}`), `unit`.
- `data` (`:binary`, `select_by_default? false`), `thin` (`:binary`,
  `select_by_default? false`), `thin_stride`, `byte_size`.
- Unique `[cycle_id, role]`. `:store` is an upsert on that identity, so at-least-once writes
  can't duplicate rows.
- `custom_statements`: `ALTER TABLE acquisition_channel_data ALTER COLUMN data SET STORAGE
  EXTERNAL` (down: `SET STORAGE EXTENDED`). Float data barely compresses, and uncompressed
  TOAST lets `substring(data from o for n)` read only the chunks it needs.

*Alternatives:* a hypertable (rejected: one row per cycle, not a time series);
`float8[]`/`bigint[]` columns (rejected: they tie the schema to ArrayOf, cost more space, and
can't hold `<f4`/`<u2` matrices); files on disk (rejected: they would escape session deletion
and backups).

Each channel row is written in its own statement from the fetch task, with a repo `timeout`
of 60 s. A write that fails because the database can't be reached is retried with backoff
(`DBErrors.transient?/1`) while the task holds the data, up to 10 minutes. After that the data
is dropped, logged, and the cycle is marked incomplete. Memory is bounded to one controller's
fetch at a time per session.

`SecNode.disk_size_bytes` becomes the existing parameter sum plus
`sum(:acquisition_cycles, :data_bytes)`.

### 7. Restart and reconnect

At `init` (via `handle_continue`), the recorder reads the session's unfinished cycles and the
current controller statuses from `NodeValues`, then reconciles each controller. A read that
fails because the database can't be reached (or a process of it exits) is retried with backoff
(1 s, doubling, at most 30 s) before any status is handled. Any other read error is logged, and
the recorder starts without the stored cycles: current statuses still apply, so a running
acquisition gets its cycle. Only the
newest unfinished cycle of a controller is kept; older ones (left by a lost write) are done
without data, since the newer start cleared the buffers.
The same logic runs whenever recording becomes possible again after a reconnect:

- An open cycle with the controller BUSY stays open, marked `catch_up`. It is assumed to be
  the same acquisition, and that assumption is a known risk. The same holds for an open cycle
  carried across a disconnect.
- An open cycle with the controller not BUSY and not prepared is closed at that status
  reading's `t` (the resent original timestamp), then fetched with `catch_up: true`.
- A cycle that ends live is fetched with `catch_up: true` only when its end status is a
  resend: it arrives within 10 s of recording becoming possible and is stamped before that
  moment. A live end with an old timestamp (a node clock behind ours) is not flagged after
  those 10 s; within them it is, since nothing in a status tells a resend from a live report.
  This affects only the marker.
- A pending cycle with the controller not BUSY is fetched with `catch_up: true`.
- A pending cycle with the controller BUSY again is marked `:done`, incomplete, with no
  channels.

### 8. Aligned rows: `SecantService.AcquisitionData.aligned_rows(cycle_id, roles, opts)`

Returns `{:ok, [[t_us, v1, …, vn], …]}` or `{:error, :not_aligned | :no_time_channel}`.
`t_us = DateTime.to_unix(started_at, :microsecond) + round(t * 1_000_000)`. This is the same
shape as `PlotDB.XY.aligned/2` on the x–y branch, which can add recorded cycles as a source
later. It reads the `thin` columns by default and `data` with `full: true`.

Query count and payload: 2 queries (the cycle, then the requested channel rows with only
the needed column). With thinned data, about 20 000 rows: (n + 1) × 160 kB of bytea, for
example 480 kB for t + 2 channels. With `full: true` on a full nodebook buffer, 8 MB per channel. That is
acceptable for an explicit full read and is why the thinned copy exists.

### 9. Session page cycles list

`NodeBrowserLive.Index` gets an "Acquisitions" section, shown only when the session has
cycles. It loads `AcquisitionCycle.for_session` with keyset pagination of 50 per page, newest
first, with the aggregate `channel_roles` (`list(:channel_data, :role)`). No `data` or
`thin` column is selected. That is 1 query per page (the first page is the existence check), and
under 10 kB per page, even on a week-long session with 5 000 cycles. For live sessions the
recorder broadcasts on `Topics.acquisition_cycles(uuid)` whenever a cycle changes. The page
re-reads the changed cycle and `stream_insert`s it. Markers: running, pending fetch,
truncated (with a tooltip on the buffer limit), incomplete (missing roles), catch-up.

## Risks / Trade-offs

- [A disconnect during BUSY, with another client running stop+go before the reconnect]
  → The data fetched belongs to the newer acquisition, and the open cycle can't tell. →
  `catch_up` marks it, the browser shows it, and this is documented. A real fix needs node
  support (an acquisition id).
- [A buffer overflowing in nodebook] → Early samples are silently lost on the node. → The
  `truncated` flag, once nodebook declares each channel's `max_points` as the result's
  `maxlen`. Until then, nodebook cycles with dropped samples aren't flagged. Only incremental
  fetching (out of scope) can avoid the loss.
- [Large replies] → 1 M points is about 20 MB of JSON, decoded into a list of 1 M floats
  (roughly 30–40 MB transiently in the fetch task), and the node's connection is busy for the
  transfer. → One channel at a time, one cycle per session at a time, packed into a binary
  immediately. The fetch task's heap is freed when it exits.
- [A `get_data` reply slower than the client's 5 s timeout, likely only near a full
  1 M-point buffer] → The channel is retried twice, then missing, and the cycle is marked
  incomplete. Each attempt makes the node encode the whole buffer again. → Measured before
  implementation (task group 1). Fetch telemetry shows reply times in use. A per-request
  timeout in secant_client is the follow-up if needed.
- [`go` immediately after the end of a cycle] → The supersede guard discards data that may
  be from the new cycle. The cost is losing that cycle's data instead of storing wrong data.
- [An unexpected status sequence, such as BUSY → DISABLED] → It is treated as an end (not
  BUSY, not prepared). That errs on fetching, so data is kept.
- [The node clock differs from the server clock] → Cycle times use the node clock, like the
  readings, so cycle times and readings stay consistent with each other.

## Migration Plan

- One migration generated with `mix ash.codegen record_acquisition_data`. Codegen does not
  touch the dev database. The migration adds the `acquisition_cycles` and
  `acquisition_channel_data` tables, their indexes and the `STORAGE EXTERNAL` statement. It
  does not change `readings` or any hypertable, and no existing data is rewritten. Existing
  sessions have no cycles.
- No dependency changes.
- Rollback: the `down` migration drops both tables. Without the recorder child, nothing else
  depends on them. `disk_size_bytes` reverts with the code.
- The user runs migrations on the dev DB. The plan never runs mix against it.

## Open Questions

- A per-request command timeout in secant_client is not needed by the measurements (see
  Measurements). Revisit only if fetch telemetry shows timeouts on slow links.
- The retry delays (5 s, 30 s) may need tuning against a real nodebook potentiostat.

## Measurements

Measured on 2026-12-08 against nodebook `main` (eb8a0c4, frappy 0.20.8), using the nodebook channel classes with prefilled buffers (`max_points` 1 000 000) on the dev machine over loopback. UDP discovery was disabled, so no secant-service picked up the bench node. The node side is the time from sending `do <ch>:_get_data` to the end of the reply line, taken as the median of 3 runs. The client side runs secant_client's framing algorithm on 64 KiB packets, then `Jason.decode`, then packing to `<f8`.

| channel (values) | points | reply | node + transfer | client decode | pack |
|---|---|---|---|---|---|
| `t` (`i * 0.001`) | 100 000 | 0.9 MB | 0.055 s | — | — |
| `current` (~1e-6) | 100 000 | 2.3 MB | 0.080 s | 0.053 s | 0.007 s |
| `cycle` (int) | 1 000 000 | 3.9 MB | 0.280 s | 0.175 s | 0.109 s |
| `t` | 1 000 000 | 10.3 MB | 0.556 s | 0.362 s | 0.089 s |
| `potential` (~0.5) | 1 000 000 | 20.1 MB | 0.719 s | 0.533 s | 0.083 s |
| `current` | 1 000 000 | 23.3 MB | 0.838 s | 0.588 s | 0.094 s |

Framing took under 10 ms in every case. The worst case inside the client's 5 s window is a full 1 M-point `current` buffer: about 0.84 s on the node plus 0.6 s to decode, so about 1.5 s. Over a real network, add the transfer time: about 0.2 s for 23 MB at 1 Gbit/s, or about 1.9 s at 100 Mbit/s, which gives about 3.4 s. Copying the decoded list from the parser through the statem to the caller was not measured. Dev logging is at `:info`, so secant_client's debug log of the full reply is never built.

**Verdict:** no secant_client change. The default 100 000-point buffer takes under 0.15 s per channel. A full 1 M-point buffer fits within 5 s on a gigabit or local connection, and is tight only on a 100 Mbit link. Fetch telemetry (Decision 4) will show if that happens in use.
