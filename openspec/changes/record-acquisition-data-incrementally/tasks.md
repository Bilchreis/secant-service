# Tasks

## 1. Data model

- [x] 1.1 Add `AcquisitionChannelChunk` (`acquisition_channel_chunks`, unique on cycle, role and start, cascade on cycle delete) with `:store` (upsert) and `:for_cycle`; add `acquisition` to `AcquisitionCycle`. Generate the migration with `mix ash.codegen`.
- [x] 1.2 `SecNodes.store_acquisition_chunk/1`, `acquisition_chunks/1`, `delete_acquisition_chunks/1`.

## 2. Detection and decoding

- [x] 2.1 `Acquisition.recordable_channels/2` adds `since` (the `data` member's datainfo); `Acquisition.incremental?/1`.
- [x] 2.2 `Decode.truncated?/2` compares only a matrix's last dimension; `Decode.join/1`, `Decode.joined_end/1`, `Decode.thin/2` with a given stride, `Decode.thin_stride/1`.

## 3. Recorder

- [x] 3.1 Poll timer, `:poll` tasks in the fetch slot, the client loop with late-reply handling, chunk storage.
- [x] 3.2 Progress per cycle: positions, `acquisition`, `sample_count` on the cycle row; finalising on complete, on a new acquisition id, on supersede and after 3 polls of an ended cycle.
- [x] 3.3 `:finalise` tasks: join per channel with one thinning stride, store, delete the chunks.
- [x] 3.4 One thinning stride per cycle for `get_data` cycles too.

## 4. Reading

- [x] 4.1 `AcquisitionData.aligned_rows/3` uses `acquisition` as the time origin.
- [x] 4.2 The "incomplete" tooltip names a missed end.

## 5. Tests

- [x] 5.1 `acquisition_recorder_incremental_test.exs`: chunks while BUSY, joined at the end; hold; prepare during a run; complete while BUSY; a new acquisition id; a late reply; a full buffer; restart continues from the stored index; a failing channel.
- [x] 5.2 Decode: `truncated?` of array-sample matrices, `join`, a given stride.

## 6. Council round 1

- [x] 6.1 Ids: an older id is a late reply; id 0 ends the cycle without opening one; a cycle's first id needs the recorder's yes (`may_adopt`); chunks carry their acquisition, and positions and joining use it.
- [x] 6.2 Finalising: cut at the shortest channel; write the done row before deleting chunks; keep chunks of a channel that wasn't stored; clear `sample_count` when finalising fails.
- [x] 6.3 Done channels stay done; a cycle that ends with every channel done is finalised at once; an empty acquisition stores an empty chunk; a reply without samples while more wait ends the poll.
- [x] 6.4 An unfinished open cycle found at start that is finalised is written as pending first; the ids of all unfinished cycles count as the controller's newest.
- [x] 6.5 Tests for each, and the late-reply test asserts the requests sent.

## 7. Council round 2

- [x] 7.1 Forget the controller's newest id when recording becomes possible again; log a refused id.
- [x] 7.2 A cycle with every sample stays complete when a newer id ends it.
- [x] 7.3 Poll at once when an open cycle's controller enters Preparing.

## 8. Council round 3

- [x] 8.1 Note only ids a reply confirmed; forget the newest id on id 0.
- [x] 8.2 Until a cycle's id is confirmed after a reconnect, a lower id is another acquisition.
- [x] 8.3 ~~End the cycle when its controller enters Preparing during a run~~ (reverted in round 4: a queue reload passes Preparing).
- [x] 8.4 A cycle finalised from chunks keeps their acquisition id.

## 9. Council round 4

- [x] 9.1 Preparing polls at once and keeps the cycle open; a queue reload mid-run stays one cycle.
- [x] 9.2 An ended cycle, still its controller's latest, that sees a newer id ends at that id's time and opens a cycle for it.
- [x] 9.3 A lower id forgets the controller's newest id.
- [x] 9.4 `may_adopt` answers only the running poll task.

## 10. Council round 5

- [x] 10.1 An open cycle with a channel complete ends at the current status unless BUSY, so a failing channel can't keep it open.
- [x] 10.2 Stored cycles' ids are not noted as the newest at start; an id another known cycle has is refused.
- [x] 10.3 An open cycle offered an id later than its start ends there, and a cycle opens for the id.
- [x] 10.4 A cycle doesn't end at a status older than its start.

## 11. Council round 6

- [x] 11.1 A channel failing after a reply was accepted still confirms the cycle's id.
- [x] 11.2 At start, the open cycle (else the last recorded) is the controller's newest, not the latest start time.
- [x] 11.3 An id not newer than the controller's newest is refused before the "later than the cycle's start" split.
- [x] 11.4 Id 0 ends a cycle without an id too, and forgets the newest id.
- [x] 11.5 An ended cycle, still its controller's latest, offered an id later than its start ends there and opens a cycle for it.

## 12. Council round 7

- [x] 12.1 Turn reply keys into strings before matching (the client decodes existing atoms as atoms); the matrix check too; the test fakes decode the same way.
- [x] 12.2 Id 0 that ends an open cycle forgets the controller's status, so the next BUSY opens a cycle.
- [x] 12.3 Id 0 doesn't end a running (plain BUSY) cycle without an id.

## 13. Council round 8

- [x] 13.1 Forget the controllers' statuses when recording becomes possible again; an unknown status counts as running.
- [x] 13.2 An incremental cycle with its id confirmed since recording became possible is not marked as a catch-up.
- [x] 13.3 A test ties the fake's reply decoding to `SecantClient.Parser`.
- [x] 13.4 The restart scenario names a recorder restart; a service restart is a known gap.

## 14. Finish

- [x] 14.1 Check against a nodebook potentiostat sim: a reviewer ran the real client and recorder against nodebook main's sim in 11 scenarios (hold, prepare mid-run, queue reload, TCP drop, recorder and node restarts, legacy fetch); every stored channel matched the node's `_get_data`.
- [x] 14.2 Run `mix precommit` and fix every issue it reports.
