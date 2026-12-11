# Design

## Context

The node side is specified in #239 (nodebook `schema/buffered_acquisition.yaml`, MRs !34 and !35). The node keeps no state per client: the client sends the index it wants, and the reply carries `acquisition`, `start`, `total`, `complete` and `data`. The recorder (`AcquisitionRecorder`) already opens and closes cycles from the controller's status and runs one task at a time for fetching.

## Decisions

### 1. Per controller, not per channel
A controller is incremental only when all its recordable channels are. Mixing per channel would need two fetch paths for one cycle, with the supersede guard applying to one of them only. nodebook's potentiostat channels all share the class.

### 2. One task slot for fetching, polling and joining
The recorder's single `fetch` slot now holds a `:fetch` (end of cycle, `get_data`), a `:poll` (`_get_data_since`) or a `:finalise` (joining chunks). Like a fetch, a poll waits until the cycle rows are written, since chunks reference them. Only one task writes chunks at a time, so joining never races a poll that is still storing. A poll is due every 2 s (`:acquisition_poll_interval`), and at once when a cycle closes.

### 3. Storage: append-only chunks (option 7a of #239)
Rewriting the whole `bytea` on each poll costs O(n²) over a long run, and keeping chunks in memory loses data on a crash. Each reply is a row of `acquisition_channel_chunks` `(cycle_id, role, acquisition, start, count, elementtype, len, data)`, unique on `(cycle_id, role, start)`. At the end, each channel's chunks of the cycle's acquisition are read (one channel at a time, so memory stays at one channel's data, as with `get_data`), joined, and cut at the shortest channel (rule 5). They are stored as before. The task then writes the done cycle row itself, and deletes the chunks only after that and only if every channel that had chunks was stored. A stop between the two steps leaves chunks of a done cycle, not a done cycle without data.

Joining sorts by `start` and takes each index once, stopping at a gap. Overlaps happen when a poll is cancelled after storing chunks the recorder didn't learn about: it then re-reads the positions from the stored chunks and may fetch a range again.

### 4. Positions
The next index per role is kept on the cycle in memory. It is nil after a restart or a cancelled poll; the poll task then derives it from the stored chunks (`Decode.joined_end/1`), and takes the acquisition from them when the cycle row has none yet, so it can't continue a cycle with another acquisition's samples. The cycle's `sample_count` is the smallest index over its roles (rule 5: channels line up by index), written to the cycle row when it changes.

### 5. Late replies and the first id
A reply whose `start` is not `min(pos, total)`, or whose id is older than the cycle's, is ignored and the request repeated, at most 3 times per request. Ids only grow while the node runs, so only a newer id means another acquisition, with one exception: a late reply can't cross a reconnect, so until a reply confirms a cycle's id after recording became possible again (`confirmed`), any other id, lower too, is another acquisition. This covers a node restarted mid-run with its clock set back.

A cycle without an id asks the recorder before it takes the id of its first reply (`{:may_adopt, ...}`, like the `may_store` question of the end-of-cycle fetch). The recorder says no when the cycle has been replaced by a new one, when the id is not newer than the controller's newest, or when the id (a start time) is after the cycle's end. nodebook assigns a new `go`'s id before its PREPARING and BUSY statuses, so the end check is what refuses an ended cycle the next acquisition's id; it relies on the id and the status timestamps sharing the node's clock. A yes records the id at once and writes it to the cycle row.

The controller's newest id is forgotten whenever recording becomes possible again, and when a reply has id 0: a node restarted with its clock set back gives ids below the old ones, and they must still be recorded. Only an id a reply confirmed is noted as the newest, never one a cycle carried over from before, including the stored cycles read at start; an id another known cycle of the controller has is refused instead.

A cycle without an id that is offered an id later than its start, and not older than the controller's newest, missed that acquisition's BUSY: nodebook assigns the id at `go`, before PREPARING and BUSY, so the cycle stayed open through `prepare` and `go` (every poll failed meanwhile). The recorder ends it at the id's time and opens a cycle for the id; an ended cycle only if it is still its controller's latest. After a node's clock stepped back its ids may run ahead of the clock (`MIN_ID_STEP`); then this splits a cycle needlessly, but still records the data. A refusal because the id isn't newer is logged, since nothing is recorded then.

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

- A session whose node never becomes recordable again under the same uuid keeps its open or ended cycle's chunks unjoined: the cycle shows as unfinished and its samples are only in `acquisition_channel_chunks`. A service restart gives the node a new session uuid (the client keeps it only in memory), so this happens on every deploy during a run; the new session records the acquisition again from index 0, so nothing is lost. Joining the old session's chunks when it is archived (it needs only the database) is a follow-up.
- The client logs every command request at info level, so a polled potentiostat logs one line per channel and poll (about 390 000 a day for one running acquisition). Lowering that line is a change to the client.
- A `_get_data_since` reply that never arrives leaves a stale entry in the client that swallows the next reply of that channel, so two polls in a row fail; an ended cycle survives one such loss within its 3 polls.
- Chunks of a cycle whose final delete failed stay until the session is purged.
- At start, the newest unfinished cycle of a controller is its open one, else the last recorded (`inserted_at`), not the latest `started_at`: the node's clock may have stepped back.
- After a service restart, a dropped cycle's id is not remembered: a late reply of it, the first reply a new cycle gets, would give it that id. The client drops replies to timed-out requests, so this needs a late reply it didn't drop.
- A cycle ended by a poll at a Prepared or Preparing status keeps that end status when the node sends its next status (IDLE) right after `complete`.
- Chunk rows are not compacted while a cycle runs: one per channel and poll that brought samples, about 43 000 per channel for a 24-hour run. Reading their positions after a reconnect and joining them at the end reads them all; this hasn't been measured on multi-day runs.

- A node that never reports `complete` keeps an ended cycle polled for 3 more polls, then finalised as incomplete.
- `_get_data_since` replies use the client's normal 5 s command timeout; a chunk is small, so this is far from the limit.
