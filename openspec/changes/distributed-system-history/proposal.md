# Proposal

## Why

A system spread over several nodes can only be looked at live. Once an evening's measurement is over, its recordings are separate sessions of separate nodes, and only a node's own part of the system can be opened in a historical view. Nobody can see the whole system as it was at 18:10, which is what looking back at a measurement needs. The sessions that belong to a system are recorded since `distributed-system-records`, so this can be built now.

## What Changes

- A distributed system has a historical view at `/distributed/<path>/history`. It shows the assembled system read-only as it was at a chosen time, with the timeline, session interval, scrubbing and playback of the historical view of a session.
- The timeline covers one **run**: a stretch in which the system was recorded without a break of an hour or longer. Runs are worked out from the recordings, not stored and not set up by hand.
- One lane per node shows when it was recorded and where a new session of it began, for example after a restart with a changed description.
- At each time the view uses the sessions of that time. A node that was not recorded just then keeps its last values, marked as such.
- Plots show the session at the chosen time, and change when the cursor crosses into another one.
- The user can move between a system's runs, and gets to them from the live view, from the Systems page (also while all nodes are off) and from a node's recording.
- When a system is first remembered, the service adds the earlier sessions that declared it. This brings in recordings from before systems were remembered, and those of a system that was forgotten and came back.

## Out of scope

- Plots that join several sessions into one line.
- Keeping, starring, deleting or exporting a run as a whole. Retention still works per session, so an old run can lose one node's part before the others.
- Collections of systems or nodes, such as experiments.
- Naming runs, or moving their limits.
- Sessions without recording spans, from before those were recorded. They stay in the data browser.
- Readings a node stamped later than its recording ended, because its clock runs ahead. The timeline of a run ends with the recording.

## Capabilities

### New Capabilities

- `distributed-system-history`: the historical view of a distributed system: its runs, the sessions used at a time, the lanes, the ways to it, and finding earlier sessions.

### Modified Capabilities

- `system-view-widgets`: the mark for values of a disconnected node also appears in the historical view of a distributed system, for nodes not recorded at the chosen time.
- `system-views`: the live view of a distributed system links to its history, and bodies there get the addresses of the subsystems' histories.

## Impact

- **Pages:** the historical view of a session (`NodeBrowserLive.System`) becomes a page for either a session or a run. The live view, the Systems page and the recording page get links. One new route.
- **Assembling:** `SecantService.Systems.Distributed` is used on stored descriptions.
- **Database:** no migration. Creating the record of a system also adds rows for earlier sessions.
- **Definitions:** view bodies need no change. A body sees which roles were not recorded in the same way as it sees disconnected ones.
- **Depends on** `distributed-system-records`, which has to be migrated and archived first.
