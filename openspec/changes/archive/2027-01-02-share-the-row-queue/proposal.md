# Proposal

## Why

Three processes write rows that say when something was recorded or acquired: `RecordingTracker`, `AcquisitionRecorder.EndOfCycle` and `AcquisitionRecorder.Incremental`. Each has its own copy of the same small queue that survives a database outage: one write at a time, a newer version of a row replaces the one that waits, and what is left is written when the process stops. A fix in one copy is easily missed in the others, and has been: on a stop, only the tracker repeats a write that fails.

## What Changes

- The queue becomes one module, which the three processes keep in their state.
- All three repeat a failed write on a stop until their time for it is over, as the tracker does now.
- A write that exits, for example because no process of the database is there, is repeated after a pause. The recorders dropped the row, or tried again without a pause.

Out of scope:

- The writer of readings (`NodeDBWriter`). It handles batches, splitting and a limit on memory, and shares nothing but the idea.
- What is written and when, the pauses between attempts, and the time a process has on a stop.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. No requirement changes: that recorded cycles and spans outlast an outage is specified already.

## Impact

- **Code**: a new module, `SecantService.RowQueue`; less code in the three processes.
- **Database**: no migration, no changed rows or queries.
- **Order**: builds on `finalise-cycles-with-oban`, which changes the same lines of `Incremental`.
