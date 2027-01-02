# Design

## Context

See proposal.md for the motivation. The three copies, after `finalise-cycles-with-oban`:

| | `RecordingTracker` | `EndOfCycle` | `Incremental` |
|---|---|---|---|
| after a failure that may pass | waits for the next heartbeat | waits 5 s | waits 5 s |
| after a write | forgets an ended span | tells the pages | tells the pages, and hands a finished cycle to the finaliser |
| after a refusal | may carry on another open span, else logs and drops | logs and drops | logs and drops |
| after a crash of the write | tries again with its next change | tries again at once | tries again at once |
| on a stop | repeats until the time is over | tries each row once | tries each row once, and hands over |

## Goals / Non-Goals

**Goals:**

- The rules that are the same are written once, and can be tested without a process.

**Non-Goals:**

- A process or a behaviour for it. The three processes stay as they are around it.
- Fewer lines at any price. If the tracker turns out to need more special functions than it saves, it keeps its own queue, and the two recorders share this one.

## Decisions

### A struct, not a process

`SecantService.RowQueue` is a struct in the state of its owner, with functions on it. The write runs in a linked task of the owner, as now, so the owner gets its result as a message. All three owners trap exits.

- `put(queue, row)`: adds a row, or replaces the waiting one with its `id`.
- `flush(queue, write)`: starts writing the first row, unless a write runs or the queue is paused. `write` takes a row and returns `{:ok, _}` or `{:error, _}`.
- `result(queue, message)`: for a message of the owner. `:ignore` if it is not about the queue's task, else one of
  - `{:written, row, queue}`: the row is gone, unless a newer version has replaced it
  - `{:retry, error, queue}`: an error that may pass. The queue is paused.
  - `{:refused, row, error, queue}`: the database does not take the row
- `drop(queue, row)`: removes a row, unless a newer version has replaced it.
- `pause(queue)` and `resume(queue)`. The tracker resumes on its heartbeat, the recorders after 5 s.
- `rows(queue)`: the row that is being written and those that wait, to see whether a handover is among them, or nothing at all.
- `update(queue, fun)`: changes the list of waiting rows. Only the tracker needs it, to put a row before others or to give one another id.
- `drain(queue, write, deadline)`: writes what is left, also if the queue is paused, and repeats failures that may pass until the deadline. Returns the rows that were written, those that were refused with their errors, and the queue with what is left.

After a failure the row always stays where it is, and the owner decides what becomes of a refused one. So a stale open row is never put back over the closed one that has replaced it, and the tracker's handling of two open spans stays in the tracker unchanged.

What a process does after a write, a refusal or a stop stays in that process.

*Alternatives:* a GenServer per queue. It would have to be stopped after its owner and before the database, and the tracker's handling of two open spans needs the queue and its own state in one step.

### A crash of a write is a failure that may pass

The recorders turn an exit into an error, which then counts as a refusal and drops the row, for example if there is no process of the database. In the queue an exit counts as an outage: pause, then again. A raised exception is judged like a returned error, so a row that always raises is refused and does not block the queue. `DBErrors` also knows the one Ecto raises while the repo is being restarted.

### The handover is part of the row

`Incremental` marks a row that ends a cycle for the finaliser with a key of its own, `handoff`, and removes it before the write. It is always the last version of its row. No poll starts while a row with the mark is in the queue, as now, since a second open cycle would be refused.

### A stop with a running fetch

`EndOfCycle` writes what waits, waits for a fetch that is storing a cycle, and writes again, all within 5 s, as now. The fetch runs on meanwhile, so it needs no time of its own. What the first step could not write stays in the queue for the last one.

*Alternative:* at most half of the time for the first step. This would only help if a write hangs, and then the last step would most likely hang as well.

## Risks / Trade-offs

- [One fault now affects three processes] → the queue has its own tests, and the tests of the three processes for outages, refusals and stops keep what they check.
- [A stop of a recorder can take longer, since it repeats failed writes] → within the same 5 s that it has now.

## Migration Plan

None. No stored data and no configuration changes.
