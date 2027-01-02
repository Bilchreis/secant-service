# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- `Finaliser` is a GenServer. Recorders hand cycles over with a cast, `NodeManager` asks for a sweep when it archives a session, and a timer sweeps every five minutes. Its queue is lost when the service stops. The recorder or the sweep then finds the cycles again.
- The sweep must not take a cycle that a recorder still works on. It reads that from two registries: which cycles are polled (`Registry.AcquisitionPolling`), and whether a controller's recorder has read its unfinished cycles and so has registered those it takes up (`recorder_ready?/2`).
- Oban 2.24 (basic engine) runs already, for the triggers of `SecNode`. Its cron and lifeline are configured, and the lifeline deals with jobs that have been executing for 30 minutes.
- One service runs per database. This is documented, not enforced.

## Goals / Non-Goals

**Goals:**

- Chunks are deleted only when the channel data holds their samples.
- No job takes a cycle away from a recorder, also when the job was created before a restart of the service.
- Recorders and `NodeManager` never wait for the database because of a handover.

**Non-Goals:**

- Exactly one attempt per cycle. Joining again gives the same rows.
- A lock between recorder and job. It isn't needed, see "Only what is stored is deleted".

## Decisions

### One worker, two kinds of jobs, one attempt each

`Finaliser` becomes `use Oban.Worker, max_attempts: 1` with its own queue, `acquisition_finaliser`, limited to 2 as now. A job with a `cycle_id` finalises that cycle. A job without arguments sweeps: it creates a job for each cycle that waits for one. The sweep runs every five minutes, so it is the retry as well, and no job needs attempts, pauses or a state of its own.

A cycle has one job at a time: cycle jobs are inserted one by one with `unique: [period: :infinity, states: :incomplete]`. Sweeps are not unique, since a second one does no harm and a stuck one must not block the others.

*Alternatives:* Oban's own retries with growing pauses. They are sooner after a short outage, but add a second mechanism next to the sweep, and a job in a long pause blocks a new one for the same cycle. Plots read the chunks meanwhile, so five minutes cost nothing. Or an AshOban trigger on `AcquisitionCycle`: its scheduler selects records by an expression over the database, but what may be finalised also depends on the registries of the running service.

### Every job checks that it is its turn

The queue in memory forgot everything at a restart. A job does not, so it can run when a recorder has taken up the cycle again. One function decides, for the sweep and again in each job, once the service is up (see below):

| The cycle | |
|---|---|
| is done | its turn: what is left of its chunks is stored and deleted |
| is of a session that is not active, and no services of it run | its turn |
| is pending, the services of its session run, and its recorder is ready and does not poll it | its turn |
| anything else | the job ends. A handover or a later sweep creates the next one |

A cycle that is polled is never touched, whatever else holds, as now. `recorder_ready?/2` is asked before `polled?/1`, since a recorder registers what it polls before it says that it is ready. For the same reason `Incremental` hands over what it finds at its start after it has said so, not before.

The sweep's rule that a pending cycle must be 30 s old goes away: it kept the sweep from overtaking a handover, and now both lead to the same job.

The check is made once more right before the cycle is marked as done, and the row must still be the one the job started from. If the recorder was started again during a long join, and has taken the cycle up or even written its row, the job ends. The recorder hands the cycle over again, or the next sweep finds it.

An open row without an acquisition id and without chunks, which only a much older version left behind, holds no data. `Incremental` enqueues it as it is, which the table would refuse forever. It now writes it as done itself, through its write queue, and opens no cycle before that is written. That it has no chunks must have been read. If reading them fails, the recorder reads its unfinished cycles again later, as it does for other errors there.

### Only what is stored is deleted

A job does the same for every cycle, done or not:

1. It joins, for every channel, what is stored already and the chunks. Stored samples come first and are never replaced; chunks only add what comes after them. A channel that lacks nothing is left as it is.
2. It ends with an error if a result is shorter than the end of the last chunk, if a channel is not in the description, or if one can't be stored. Nothing is deleted then.
3. The thinned copies of all channels get one stride from the longest of them, as now.
4. It writes the cycle as `:done`. The row of a cycle that is done already is not changed, so its sample count and size can be a little too small, and it stays marked as incomplete.

Then one statement deletes all chunks of the cycle that are covered by its channel data (`start + count <=` the stored length of their role). A plot reads the chunks or the channel data, and never finds half of the chunks.

So the order of events does not matter, and no lock is needed. A chunk that arrives during the join, because the recorder was started again, is not deleted. The next sweep finds it and adds its samples.

*Alternative:* mark the cycle as done and remember the missing channels. This needs a new state that every reader has to know. An unfinished cycle is plotted from its chunks already.

### Errors

The loop in `Common.retrying/4` stays for the end-of-cycle recorder only. The finaliser logs one line per failed job with the cycle and the channel. The error is cut short, as an Ash error can hold the samples it failed on. The same text goes to the job's `errors`, which also tell of a job that took too long.

A job ends after 20 minutes at the latest (`timeout/1`), before the lifeline would take it for lost after 30.

### A handover is a task

`Finaliser.enqueue/1` and `sweep_soon/0` insert their job in a task of `SecantService.TaskSupervisor` and return at once. If the insert fails, a warning is logged and the next sweep finds the cycle. `sweep_soon/0` replaces `sweep_session/1`: looking at all sessions costs one query, which the cron job does anyway.

*Alternative:* insert the job in the same transaction as the cycle's `:pending` row. Then no cycle waits for the sweep, but if Oban is down at that moment the row is lost as well.

### Nothing is finalised before the web server is up

A job that is due runs as soon as Oban starts. A service that is started twice on the same port must end without changing an acquisition cycle (`session-continuity`). So it is no cycle's turn until `RecordingControl` runs, the process that the application starts last, after the web server.

*Alternative:* start Oban after the web server. Then it would also stop first, while sessions can still be archived or begin. Both create jobs, and fail without Oban.

### The registry of the recorders moves to them

`Registry.AcquisitionPolling` was a child of the application, since the finaliser was one. If it ever restarts, the recorders have to register again. So it goes where the other registries of the node services are, in `NodeRuntime`, which restarts the recorders after it.

### Finished jobs are deleted after a week

The sweep alone adds about 100,000 jobs a year, and nothing deletes finished ones now. `Oban.Pruner` with `max_age` of a week applies to all queues. Nothing reads finished jobs: AshOban's triggers are unique among unfinished jobs only.

## Risks / Trade-offs

- [The service ends while a cycle is joined, and the join takes longer than Oban waits (15 s)] → the job counts as executing until the lifeline gives up on it, up to half an hour later, and then the next sweep creates a new one. Before, the cycle was joined seconds after the start. Plots read the chunks meanwhile, and nothing is lost.
- [After an error or a restart a cycle waits up to five minutes for the sweep] → before, 10 s. It is plotted from its chunks meanwhile.
- [A channel that is refused for good is tried every five minutes] → one line in the log for each, which says what is wrong. Before, its samples were deleted.

## Migration Plan

No migration and no manual step. The first sweep creates jobs for cycles that were left. Going back to the previous version leaves jobs in a queue that nobody reads, and its own sweep finds the cycles.
