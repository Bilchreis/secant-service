# Design

## Context

The node side is specified in #239 (nodebook `schema/buffered_acquisition.yaml`, MRs !34 and !35). The node keeps no state per client: the client sends the index it wants, and the reply carries `acquisition`, `start`, `total`, `complete` and `data`. The recorder (`AcquisitionRecorder`) already opens and closes cycles from the controller's status and runs one task at a time for fetching.

## Decisions

### 1. Per controller, not per channel
A controller is incremental only when all its recordable channels are. Mixing per channel would need two fetch paths for one cycle, with the supersede guard applying to one of them only. nodebook's potentiostat channels all share the class.

### 2. Split end-of-cycle vs. per-controller ID-driven incremental recorders + DB-only Finaliser
`AcquisitionRecorder` is a thin `:one_for_one` supervisor under `NodeServices` that separates the two protocols:
- `AcquisitionRecorder.EndOfCycle` handles all non-incremental (`get_data` / `_get_data`) controllers of a node with the status-driven end-of-cycle state machine.
- `AcquisitionRecorder.Incremental` runs **one process per incremental controller** (`_get_data_since`), with an ID-driven two-state machine (`:idle` vs. recording one active `acquisition` ID).
- `AcquisitionRecorder.Finaliser` runs outside `NodeRuntime` (directly under `SecantService.Application`) using `SecantService.TaskSupervisor`. Joining chunks, thinning, writing `acquisition_channel_data`, marking `:done`, and deleting chunks never blocks live polling on any controller and survives node disconnects or recorder restarts. A startup/periodic sweep and a session-archive hook (`Finaliser.sweep_session/1`) also finalise any orphaned chunks left behind by service restarts or archived sessions, skipping cycles currently registered in `Registry.AcquisitionPolling`.

### 3. Storage: append-only chunks (option 7a of #239)
Rewriting the whole `bytea` on each poll costs O(n²) over a long run, and keeping chunks in memory loses data on a crash. Each reply is a row of `acquisition_channel_chunks` `(cycle_id, role, acquisition, start, count, elementtype, len, data)`, unique on `(cycle_id, role, start)`. At the end, each channel's chunks of the cycle's acquisition are read (one channel at a time, so memory stays at one channel's data, as with `get_data`), joined, and cut at the shortest channel (rule 5). They are stored as before. The task then writes the done cycle row itself, and deletes the chunks only after that and only if every channel that had chunks was stored. A stop between the two steps leaves chunks of a done cycle, not a done cycle without data.

Joining sorts by `start` and takes each index once, stopping at a gap. Overlaps happen when a poll is cancelled after storing chunks the recorder didn't learn about: it then re-reads the positions from the stored chunks and may fetch a range again.

### 4. Positions
The next index per role is kept on the cycle in memory. It is nil after a restart or a cancelled poll; the poll task then derives it from the stored chunks (`Decode.joined_end/1`), and takes the acquisition from them when the cycle row has none yet, so it can't continue a cycle with another acquisition's samples. The cycle's `sample_count` is the smallest index over its roles (rule 5: channels line up by index), written to the cycle row when it changes.

### 5. ID-driven cycles, late replies, and deduplication
No cycle row is created on `BUSY` before a positive `acquisition` ID arrives from `_get_data_since`: the node's `acquisition` ID defines the cycle, and `from_seconds(id)` is its `started_at`. Controller `status` updates trigger immediate polls and supply end-status metadata (`ended_at`, `end_status_code`, `end_status_text`). An idle controller polls on status changes and while `status` is `BUSY`, `PREPARED`, or unknown (`nil`), and stops polling while `IDLE` (after up to 3 retries if a `BUSY -> IDLE` poll failed).

A reply whose `start` is not `min(pos, total)`, or whose id is older than the active cycle's (or older than `last_acq` while idle), is ignored as a late reply and the request repeated up to 3 times. Because a late reply cannot cross a reconnect, recording becoming possible again clears `last_acq`, clears cached status, and marks any active cycle unconfirmed (`confirmed?: false`) so a node restarted with its clock set back is recognised as a new acquisition. To avoid re-recording an already-finished acquisition after a reconnect or recorder restart, an idle poll checks `SecNodes.acquisition_recorded?/3` in Postgres before opening a cycle for a candidate ID.

Because cycles are opened from the node's `acquisition` ID rather than `BUSY`, there are no `acquisition: nil` cycles, no `may_adopt` round-trips, and no timestamp comparisons between `BUSY` and `go` IDs (so a clock step where `MIN_ID_STEP` keeps IDs ahead of the clock never splits a cycle). A run that ends or fails before any `_get_data_since` reply ever arrives leaves no empty placeholder row.

### 6. End of a cycle
- All roles `complete` and caught up: an ended cycle is finalised. An open one ends first, at the controller's current status (or its own start, if that status is older), unless that is BUSY and not Preparing. An open cycle with only some roles complete ends the same way: the node sets `complete` on every channel at once, so the acquisition has ended, and the ended cycle's poll limit then applies to a channel that keeps failing. A complete node while BUSY waits for the status (rule 4 says the node sets `complete` before it leaves BUSY).
- A newer `acquisition` id: the cycle is finalised with what it has (`complete: false`, unless every channel had already given its last sample). An open one ends at the new id's time (or its own start, if that is later: a reset clock) with no end status, and a cycle opens for the new acquisition, starting at that time.
- An ended cycle that sees a newer id and is still its controller's latest (no open cycle, none started later, not superseded): it ends at the id's time if the status ended it later, and a cycle opens for the new acquisition. This records a short acquisition after `prepare` that ended before any poll saw its id.
- Id 0 (the node restarted and has no acquisition): the cycle is finalised with what it has; no cycle opens, and the controller's status is forgotten, so the next BUSY opens a cycle even without another status between. A running cycle without an id (plain BUSY) stays open on id 0: nodebook gives a BUSY controller an id, so the reply is a late one. Id 0, also for a cycle without an id yet, or an id lower than the cycle's forgets the controller's newest id.
- A cycle that ends (status) with every channel already done is finalised at once, without another poll.
- The status entering Preparing during a run polls at once, and the cycle ends there only if the node reports it complete. `prepare` ends the node's acquisition and sets `complete` before Preparing; nodebook's queue reload mid-run (`_follow_device`, `_resync`) passes Preparing within the same acquisition, so Preparing alone doesn't end a cycle. `hold` (Prepared without Preparing) keeps the cycle open.
- An acquisition without samples: the final empty reply is stored as a chunk, so the cycle is complete with empty channels, as with `get_data`.
- A new cycle of the controller (status BUSY again) or an old unfinished cycle found at start: finalised with what it has, instead of "done without data".
- An ended cycle still not complete after 3 polls (a channel failing): finalised without the missing samples.

### 6a. Status after a reconnect
The client reports a reconnected node active before `activate` has resent its values, so the controllers' statuses are forgotten whenever recording becomes possible again, and an unknown status counts as running: nothing ends a cycle or starts an end-of-cycle fetch on a status from before. The node resends every status on `activate`.

An incremental cycle whose id the node confirmed since recording last became possible is not marked as a catch-up: the id check shows its samples are its own acquisition's.

### 6b. Reply keys
The client decodes a reply's keys that already exist as atoms into atoms (`decode_report` in `SecantClient.Parser`), so which keys of the `_get_data_since` struct and its matrix arrive as atoms depends on the running system. The recorder turns them into strings before matching (`Decode.string_keys/1`), and the matrix check does the same, which also covers a matrix `get_data`. The tests' fake node sends every reply through the same decoding.

### 7. `complete` instead of a new marker
A cycle whose tail was missed is `complete: false`, which the session page shows as "incomplete". Its tooltip now also names this cause. `truncated` keeps its meaning (the buffer was full), so the page never shows a missed tail as a full buffer.

### 8. Time origin
`aligned_rows/3` uses `acquisition` (unix seconds) as the origin of `t` when it is positive. nodebook's `t` counts from exactly that time; `started_at` is when the recorder saw BUSY, after the node uploaded its queue.

## Migration

`20261210141814_record_acquisition_chunks` creates `acquisition_channel_chunks` (with a foreign key to `acquisition_cycles`, `ON DELETE CASCADE`) and adds a nullable `acquisition` (`float`) to `acquisition_cycles`. Existing rows keep `acquisition` null and behave as before. No hypertable is touched.

## Load on a long recording

A nodebook potentiostat with 9 channels gives 9 requests and at most 9 chunk inserts per 2 s poll, about 107 kB per scalar chunk. A 10 M-sample run produces about 1000 chunk rows per channel, deleted at the end. Joining reads them per channel: one query per channel plus one for their positions.

## Risks

- An acquisition that ends or fails completely before any `_get_data_since` reply arrives leaves no empty cycle row in the database (pure ID-driven trade-off).
- The client logs every command request at info level, so a polled potentiostat logs one line per channel and poll (about 390 000 a day for one running acquisition). Lowering that line is a change to the client.
- A `_get_data_since` reply that never arrives leaves a stale entry in the client that swallows the next reply of that channel, so two polls in a row fail; an ended cycle survives one such loss within its 3 polls.
- At start, the newest unfinished cycle of a controller is its open one, else the last recorded (`inserted_at`), not the latest `started_at`: the node's clock may have stepped back.
- A cycle ended by a poll at a Prepared or Preparing status keeps that end status when the node sends its next status (IDLE) right after `complete`.
- Chunk rows are not compacted while a cycle runs: one per channel and poll that brought samples, about 43 000 per channel for a 24-hour run. Joining them now runs in `Finaliser` without blocking live polling, though reading positions after a reconnect still reads the metadata rows.
- A node that never reports `complete` keeps an ended cycle polled for 3 more polls, then hands it to `Finaliser` as incomplete.
- `_get_data_since` replies use the client's normal 5 s command timeout; a chunk is small, so this is far from the limit.
