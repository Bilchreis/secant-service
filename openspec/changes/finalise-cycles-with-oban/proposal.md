# Proposal

## Why

When an incrementally fetched acquisition ends, the finaliser joins its stored parts ("chunks") into one piece per channel and deletes the chunks. If one channel can't be stored, the cycle is still marked as done without it, and the next sweep deletes the chunks of that channel: recorded samples are lost for good. One refused or timed-out write is enough.

The finaliser is also a job queue written by hand (order, deduplication, at most two at a time, retries, a timer for the sweep), although the service already runs Oban for its other background work.

## What Changes

- An acquisition cycle is done only once every channel that has chunks is stored. Until then it stays unfinished with all its chunks, and is tried again every five minutes.
- Only chunks whose samples are in the channel data are deleted. Samples that turn up after a cycle is done are added to it first.
- Finalising runs as Oban jobs. The hand-written queue, its timers and its process go away. What waits to be finalised is in the database and outlasts a restart of the service.
- The sweep for cycles that nobody finalises is an Oban cron job, every five minutes as before.
- Oban jobs that ended more than a week ago are deleted. So far none ever were.

Out of scope:

- How chunks are fetched and stored, the recorders' own write queues (next change, `share-the-row-queue`), and the writer of readings.
- Reporting a full database in the UI (#340).
- Samples behind a gap in a channel's chunks. The recorder asks for the next sample it lacks, so it leaves no gaps.
- New texts or markers on the pages. An unfinished cycle is already shown as unfinished.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `acquisition-recording`: when a cycle counts as done, when its chunks may be deleted, and that finalising is repeated until it succeeds.

## Impact

- **Code**: `SecantService.AcquisitionRecorder.Finaliser` becomes an Oban worker. `Incremental` and `NodeManager` keep calling it. `SecNodes.cycles_needing_finalisation/1` loses its option. `application.ex` starts one process less.
- **Configuration**: one more Oban queue, one cron entry and the pruner in `config.exs`. The setting for the sweep's interval, which only the tests used, goes away.
- **Database**: no migration. `oban_jobs` shrinks.
- **Recorded data**: nothing stored is changed. Chunks are kept longer where a channel could not be stored.
- **Users**: a cycle can stay unfinished a few minutes longer after an error or a restart, and up to half an hour after the service ended while joining it. Its data is plotted from the chunks meanwhile, as now.
