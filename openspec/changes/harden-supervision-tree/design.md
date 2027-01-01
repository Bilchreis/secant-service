# Design

## Context

See proposal.md for the failures. What matters for the approach:

- Every supervisor uses the default limit of 3 restarts in 5 s. Above the application supervisor there is only Docker.
- `SecantService.BackoffSupervisor` (#336) keeps one child running: it restarts it at once the first time, then after 2 s, doubling up to 1 min, and never passes a crash on. Its child spec keeps the id of the child.
- A subscription links a process to one partition of the PubSub, a small process below it that holds the entries. All subscriptions of one process are in the same partition, so they are lost together. The PubSub starts a new, empty partition and stays alive under its name, so a monitor on the name sees nothing.
- `SystemNav.Cache` and `DistributedSystems` trap exits: they get a message when a partition dies and live on. They ignore that message. They watch only the client's PubSub, by its name.
- The fixes in decisions 1, 2, 3 and 5 were tried with patched copies of the modules in throwaway tests. The numbers below are from there.

## Goals / Non-Goals

**Goals:**

- The smallest change that removes each failure, with what is already in the code.

**Non-Goals:**

- Surviving any kill of any supervisor.
- A general mechanism for lost registrations.

## Decisions

### 1. One `BackoffSupervisor` for each web helper

In `application.ex`, `SystemNav.Cache` and `DistributedSystems` become `{BackoffSupervisor, child: ...}`, in the same place, so their tables still exist before the web server starts. Tried: four kills of each left the application running, and `NodeCase.restart_distributed_systems/1`, which finds the child by its id, still works. While one is down, `DistributedSystems.list/0` is empty and the Cache is bypassed, as today.

`:min_pause` comes from `:node_retry_interval`, as in `AcquisitionRecorder`, so tests don't wait for seconds.

*Rejected:* a plain supervisor in between, or a higher limit. Supervisors restart without a pause, so a child that crashes on start uses up any limit in milliseconds.

### 2. The web helpers check their subscriptions after an exit message

A process gets an exit message in both cases: when only its partition dies, and when the whole PubSub goes, since that takes the partitions with it. So the exit message replaces the monitor on the client's PubSub, with its reference in the state and the `:DOWN` clauses. Keeping both would report one loss twice, and `DistributedSystems` would subscribe twice and handle every message twice.

`ClientSubscription` gets `lost?(pubsub)`: whether the calling process has no subscription there any more, also true when the PubSub is not there. `subscribe/2` answers whether it succeeded, and both helpers keep that as `subscribed?`. On `{:EXIT, _, _}` they ask:

- **`SecantService.PubSub` lost:** the process stops with `{:shutdown, :subscriptions_lost}`, and its `BackoffSupervisor` starts it again at once. Its start already subscribes and reads everything.
- **Only the client's PubSub lost, and `subscribed?`:** set `subscribed?` to false, subscribe again after 100 ms and read everything again, as today after a restart of that PubSub. `DistributedSystems` also forgets the states it has heard, as today. Without `subscribed?`, a retry is already on its way. The process does not stop, because the client's PubSub restarts with every `NodeRuntime`, and stopping would empty the tabs of open pages each time.

`SystemNav.Cache` gives up on a node it could not read, and only a page that is opened later asks again. When everything restarts at once, the node's `NodeValues` may not answer yet, or too late, so the Cache reads it again after 1 s, as long as its services run. `DistributedSystems` already does this.

If the helper is started again before the PubSub has replaced the partition, its start fails and is repeated after 2 s.

Tried for both helpers and both PubSubs, with the monitor still in place: all subscriptions were back within 600 ms, a node that connected afterwards got its tab, and a restart of the client left both processes running.

*Rejected:* a module that compares and renews single subscriptions (the earlier plan). They are only ever lost together.

### 3. `PlotCache` under a `BackoffSupervisor`, in the same place

In `NodeServices`, the child becomes a `BackoffSupervisor` with `child: {PlotCache, node_db}`, a label with the session's uuid, and `:min_pause` as in decision 1. It stays before the tracker, so the order of start and stop does not change. Tried: after four kills no other process had restarted and all 6,504 values were stored in one span; before, four kills lost 15 of 4,170 values and split the span.

While the cache is down, `PlotCache.recording/4` already publishes directly.

*Rejected:* moving it to the end of `NodeServices` (the earlier plan). It then needs to trap exits and publish its batch in `terminate/2`, for the same result.

### 4. One guard for usable timestamps

A guard `is_node_time(t)` in `SecantService.Util`: a number from -62_167_219_200 to 253_402_300_799, the years 0 to 9999. `DateTime` also takes negative years, but the database does not take all of them, and no node means them. The upper limit is a whole second, so that rounding to milliseconds can't reach the year 10000. It is used wherever the `t` of a report is converted:

| Place | When `t` is not usable |
|---|---|
| `Reading.Storage.to_datetime/1` | the current time, with a warning (as today for other bad values) |
| `AcquisitionRecorder.Common.from_seconds/1` | the current time (as today) |
| `ValueFreshness` | the time of receipt, as for a value without `t` |
| `PlotDB.Builders`, `Sparkline`, `HistoryDB`, `XYPlot.Points` | the live point is skipped |

A skipped live point shows up once the plot is loaded again, at the time it was stored with.

*Rejected:* rescuing `ArithmeticError` in the writer only. It fixes the recording, but the pages convert the same value with their own arithmetic and would crash on it.

### 5. `secant_client` clears the values when a node comes back with another description

In the handshake, when the description differs, all data reports in the node's table are deleted, instead of only those of parameters that are gone. This happens where `prune/2` is called now: before the new identity is remembered and stored, before the change is announced, and before `activate`, on which a node sends all its current values again. So nothing of the new description can be deleted, and a value the node sends again with its old timestamp is stored in the new session.

A `describe` on a live connection keeps today's `prune/2`: no `activate` follows there, so a cleared value would be missing until it changes.

Tried against a small SECoP server: new values at once, new values after 2 s, the same values with old timestamps, and a parameter that only reports an error. No old value reached the new session, and resent ones were stored.

*Rejected:* filtering in `NodeDBWriter`. It can't tell a value left over from one the node has just sent again with the same timestamp.

### 6. Recording is not protected against a lost partition

When a partition of the client's PubSub dies, every `NodeDBWriter` in it stays alive and stores nothing more, without an error, while the dashboard goes on showing live values. In two runs with six nodes this hit three nodes and one node. When `Registry.NodeServices` loses its partition, recording goes on, but the next session of a node with a changed description is not recorded, with a repeated error in the log.

Both were only ever caused by killing the partition by hand. The user decided on 2027-01-01 to leave this as it is.

*Rejected:*
- **A clause in `NodeDBWriter` that stops it on `{:EXIT, _, _}`**, so that it is restarted and subscribes again. Tried: all six nodes recovered, with one value lost each. This is the fix to take if it is ever seen in practice.
- **A process linked to all partitions that restarts recording as a whole** (`RegistryGuard`, the earlier plan). Covers both cases, at the cost of a new process and a gap of 2 to 3 s for all nodes.

## Risks / Trade-offs

- [A `BackoffSupervisor` hides a permanent failure, as the service looks healthy] → Each failure is logged as an error, at least once a minute.
- [When a web helper stops for decision 2, its table is empty for a moment, and without the database the remembered distributed systems are missing until it answers] → As after any crash today. It takes a lost partition, for which no natural cause is known.
- [While `DistributedSystems` is down, a conflict between two nodes is not known, so the system page of a node's own part is not locked. Today that lasts a moment, with this change up to a minute if it keeps crashing] → Accepted. It takes a conflict and a repeated crash at once, and the dashboard can operate those modules in any case. Locking every system page instead would be worse.
- [When a `PlotCache` crashes, open plots miss up to 3 s of values, more during a longer pause, until they are loaded again] → The values are stored.
- [A crash of `PlotCache` no longer restarts the writer, which today happens to renew the writer's lost subscriptions in some cases] → Accepted with decision 6.
- [After a changed description the dashboard shows parameters without a value until the node has sent them] → Correct: nothing is known about them yet. For most nodes it takes milliseconds. If `activate` fails, they stay without a value until the node is activated again; before, old values hid that.

## Migration Plan

No migration and no effect on stored data. The groups of tasks.md are independent, except that group 2 needs group 1. Group 5 is released in `secant_client` first; here only the dependency is updated. To go back, revert the commit. The running dev server needs a restart.
