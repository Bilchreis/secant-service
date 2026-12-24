# Design

## Context

See proposal.md for the motivation. What is there:

- `NodeBrowserLive.System` shows one system of one session at a time. It owns the timeline: `wanted`/`shown`/`reading` with one read at a time, playback on a clock, the interval, the address. The matched view, its parameters and the gaps are fixed when the page opens.
- `Distributed.assemble/2` is pure and takes `[{node_id, description}]`. `DistributedSystems.view/3` (web) turns an assembly into a match with the node of each role. Plots already load by the session of their role, since live views of distributed systems need that.
- `distributed_system_sessions` has the sessions that contributed. A node kept out of a conflict is not in it.
- `recording_spans` says when a session was recorded. A session outlives its spans: the client retries a lost node for ever, and the session stays active meanwhile.
- A node gets a new session when its description changes, and every node gets one when the service restarts. The recordings of the SOTEX nodes show up to three sessions of one node next to one of another within four minutes.

## Goals / Non-Goals

**Goals:**

- One implementation of timeline, scrubbing and playback for both historical views.
- Within the same sessions, a state costs one query, as today.
- Nothing new runs while nodes are recorded; all of this is worked out when a page asks.

**Non-Goals:**

- Runs as records. Nothing refers to one, so nothing breaks when the limit of an hour changes.
- A history that follows a run while it is recorded. As for a session, it ends when the page was opened.

## Decisions

### A run is computed from the spans

One query reads the spans of the system's sessions that are not in the trash, with session, equipment id, host and port. A pure module, `SecantServiceWeb.SystemView.Runs`, ends open spans as `PlotDB.Gaps` does (now, or at `alive_until` when stale), sorts them, and begins a new run where a span starts an hour or more after everything before it has ended.

Spans are the right source, because neither the state of a session nor its age says whether something was recorded.

The hour is a module attribute. It is long enough to keep a run together over a restart of a node or the service, and short enough to separate evenings. In the recordings of the SOTEX nodes, 22 December gives two runs, split at a pause of 73 minutes.

*Alternatives:* a table of runs, written while recording: a second truth to keep in step with the spans, for a query that takes milliseconds. Or one timeline over everything: weeks of empty track around an hour of interest.

### The time is the address

`?at=` finds the run, `from` and `to` are the interval in it, and there is no id. Runs only change at their ends when a node is recorded later, so an address keeps its meaning. A time between runs belongs to the one before, which matches how values are shown: the last at or before the time.

Going to another run navigates, so the page mounts anew. A patch would have to stop playback, ignore a read under way, and rebuild the presets of the bar and the axes of plots whose session is in both runs. When the browser's back button brings a patched address of another run, the page navigates to it as well.

A run ends with its recording. A session's history also reaches to a last reading stamped later, by a node clock that runs ahead. A run does not: one session can be in several runs, so its last reading says nothing about the end of an earlier one.

### One page, two sources

The page asks a *source* for everything that differs between a session and a run:

| | Session | Run |
|---|---|---|
| open | session, spans | system, runs, spans of the run at `at` |
| state at `t` | fixed match, readings | sessions at `t`, their match or why there is none, readings |
| lanes, runs, notices | none | from the spans |
| addresses, live link | node and local name | path |

`NodeBrowserLive.System` keeps the state machine and moves what is in the left column into `SystemView.History.Session`; `SystemView.History.Run` is the right one. The route `live "/distributed/:path/history"` is a second live action of that page. Its read task returns the match together with the values, so both always change together, and a late answer cannot mix two times.

*Alternatives:* a second LiveView sharing helpers: the state machine is made of callbacks and would be written twice. Or a branch on the live action in opening, reading, addresses, links and lanes, in a page that is already long.

### Which sessions at a time

The pure `Runs.sessions_at/2` picks for each node (equipment id, else address) the session whose span covers `t`, the one that started last if several do, else the one that ended last before `t`. It runs in the page's process, over spans grouped once when the run is opened.

Then nodes that took each other's place are sorted out, by one order:

1. recorded at `t`, and part of the system by then (`contributed_at`),
2. recorded at `t`, but part of it only later,
3. not recorded at `t`, but part of the system by then, the last recorded first,
4. not recorded at `t`, and part of it only later, likewise.

A node of a later class, or further down in class 3 or 4, is left out if a node before it has its address or one of its roles. One of class 3 or 4 is also left out if another node had its address or one of its roles in any session after it ended, so that a node that was replaced does not come back when its replacement returns with less or is replaced itself. One that is left out keeps nobody else out. This needs the roles of those sessions too. There can be hundreds, so they are read together in two queries, without the descriptions, and kept. Two nodes of class 1 with one role are both kept, and the page shows the problem. A span ends when the next one starts at its address: assembling goes by address, and an interrupted span stays open for up to 45 s.

*Not recorded* is said of a node whose last span ended more than 15 s before `t`. The end of a span is only known to a heartbeat (10 s) when the service was killed, and nodes switched off together end some seconds apart. Without this, the end of a run, where the page opens, would show nearly every node as off.

The roles of a session are those of its own assembly with `Distributed.assemble/2`, so one function decides what a role is. A system name that differs only in case from another is no problem here, as in the live view of a remembered system.

What nobody recorded cannot be told: whether a session that contributed was kept out again later.

### Descriptions are read when the sessions change

The page keeps what it needs to show the current sessions: their match, parameters and slots. While the choice of sessions for `t` stays the same, the read task gets only the parameter ids and the time, as today.

When it changes, the task reads the roles that are missing, then the descriptions of the chosen sessions with `SecNodes.get_sec_node/1` and assembles. The page keeps the current sessions' trimmed descriptions, and of every session it has seen the address and roles, which are small and are all the order above needs. So nothing large is copied on a scrub step, and there is no cache to limit. Moving back over a restart reads the earlier description again.

A session that no longer exists counts as not there. Any other failure ends the read, and the page keeps what it shows, as for readings today.

`DistributedSystems` derives the acquisition and activity sources of a node from all its modules. That function becomes public and is used here too, or acquisition plots would be missing.

Whether the page has a timeline and whether the time shown has a body are two different things from here on. Today one status stands for both.

### Not recorded looks like disconnected

`Context.offline` already holds the roles whose node is not connected. In the run's history it holds those not recorded at `t`, and `Widgets.offline?/2` answers from it in historical mode too. Tooltips, and the badge on plots that now always reads “disconnected”, say “not recorded” there. A session's history leaves the set empty and looks as before. View bodies that ask `part_state/2` get `:offline` without a change.

Roles of nodes that are not in the run at `t` are absent at their declared level. The live view's `{:left, node}` is not used: a node that comes later has not left.

### Lanes are drawn by the server

A lane is a row of positioned elements over the interval on screen, above the cursor's track, with a link per session. It is laid out when the interval changes, not at every state.

The union of all lanes gives the gaps through `Gaps.from_spans/2`, which already accepts overlapping spans. Playback and “not recorded at this time” use them exactly. The lanes and both tracks draw only pauses wider than 1/1000 of the stretch they show, so each has at most about 1000 however often nodes dropped out. A pause between two sessions of a node is always drawn, since it is where a session begins.

### Earlier sessions are found with the first record

`DistributedSystems.remember/2` stores a system in one transaction. When it creates the system's row, it first adds the sessions that declare the name, with the time they were created as `contributed_at`. No column, no task and no retry of its own are needed: if the search fails, the record is not stored either, and is tried again as today.

The search selects sessions whose stored `systems` property has the name as a key, and then checks with the rule of `Distributed` that no other system of that node contains it. On the development database, with 1511 sessions, the select takes 22 ms without an index.

It must not run later: a node that was kept out of a conflict declares the same name, and would enter the history through the back door. For the time before a system was remembered nobody kept anything out, so two setups that shared a name then appear together. Where they clash, the page says so. The same holds after a system was forgotten, since what was kept out is forgotten with it.

A system that was remembered by the version before this one gets no earlier sessions, except by forgetting it. That version was never released.

*Alternatives:* no search, as recordings from now on are known anyway: then the recordings that exist to try this out with are not. Or no table of sessions, and this search on every page view: fast enough, but it cannot tell those that were kept out.

## Queries and payload

For a system with 3 nodes, 300 sessions and 700 spans, a view with 30 parameters:

| When | Queries | Size |
|---|---|---|
| Opening | 1 for the system, 1 for the spans (about 2 ms for 670 spans of 714 sessions), one `get_sec_node` per session at `t` (3), 1 for the readings | the body, lanes and gaps; a few kB for ordinary runs |
| A state, same sessions | 1, as today | changed values only |
| Crossing into another session | plus one `get_sec_node` per session not at hand | the changed part of the body |
| Its plots | one overview per plot of the changed node, as when a page opens | as today, bounded by the overview's points |

The length of a run does not matter for a state: `latest_readings/2` reads one row per parameter from the index. Playing at 600× over a restart rebuilds the plots of one node once.

The largest number of spans of one session is 5 on the development database. A node that loses its connection every minute for three weeks would give 30 000, held once by the page; what is drawn of them is bounded as above.

## Risks / Trade-offs

- [A curve ends at a restart although the node measured on] → accepted for now, the page says so, and the lane shows where the next session begins. Joining needs a rule for parameters that changed.
- [A node that came back without its part of the system is still shown as not recorded until the run ends] → its sessions do not belong to the system, so its history does not know them. Its last values are marked as not recorded, which is true for the system.
- [Retention removes sessions of a run one by one] → the run shows with the rest, as for a node that was off. Keeping runs whole is a later change.
- [An hour is the wrong limit for someone] → addresses hold times, not runs, so it can be changed or made a setting without breaking any.
- [Moving the session's history behind a source breaks it] → that step comes first and alone, with its existing tests unchanged.
- [Long continuous operation gives one run of weeks] → the same as a session of weeks today: the interval and its presets are for that.
- [A node's clock differs from the service's] → states are read by the nodes' own time stamps, as in the live plots, while spans use the service's clock. With a clock five minutes ahead, the last five minutes of a run show older values; the node's own recording has them.

## Migration Plan

No migration, and no change to stored readings. The migration of `distributed-system-records` has to run first. Rolling back means deploying the version before; sessions that were found stay recorded and do no harm there.
