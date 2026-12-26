# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- **Which systems a session declares** is only in its stored description (`sec_nodes.custom_properties`, key `systems`). Which of them are top-level follows from the roles (`SecantService.Systems.tree/2`).
- **Whether a system has a view** depends on the modules and parameters of the session and on the definitions loaded now (`SecantServiceWeb.Systems.views/1`). It cannot be stored.
- **Runs** are computed from the recording spans of a distributed system's sessions (`Runs.divide/2`), not stored.
- **When a session was recorded** is in `recording_spans`. Older sessions have none.

Measured on the development database (1,600 sessions, 1,193 of them with systems):

| | |
|---|---|
| Top-level (equipment id, name) pairs | 97 |
| Distinct (equipment id, `systems` property) pairs | 57, 150 KB of JSON, the largest 10 KB |
| Time of the query for them, with the session ids | 46 ms |
| Recording spans | 1,338, at most 5 per session; 262 sessions without any |
| Parameters per session with systems | 135 on average, at most 666 |

## Goals / Non-Goals

**Goals:**
- A list whose number of queries does not depend on the number of sessions or systems.
- One rule for what a top-level system and a view is: the existing functions, not a copy in SQL.
- One code path for the menu in the live and the historical view.

**Non-Goals:**
- Making the list fast for hundreds of thousands of sessions. See Risks.

## Decisions

### 1. Group sessions by their declaration, without a table

`SecantService.RecordedSystems` (new, read-only) holds the queries, `SecantServiceWeb.RecordedSystems` (new, pure) turns their rows into the list. The split follows the code there is: runs and views are worked out in `SecantServiceWeb`, and nothing in `SecantService` calls it.

The first query groups the sessions outside the trash by equipment id (the address, where it is blank) and `systems` property. Per group it returns the sessions with `inserted_at` and with their spans reduced to the start of the first and the whole last one. `equipment_id` is never null, so blank means the empty string. The top-level names are worked out once per group, not per session, and the groups are merged by `{equipment id, name}`.

*Alternatives:*
- **A table with a row per session and system.** It would need a migration, a backfill that parses every description, and writing it wherever sessions are stored. 46 ms does not justify that.
- **Top-level systems in SQL.** It would copy the rules for cycles and malformed properties.

Module names are not read for this. They only matter where a module and a system of one node share a name, which RFC-104 forbids; such a system can then be missing from the list and is still found through its node.

### 2. Distributed systems are taken out by the sessions that contributed

`DistributedSystems.recordings/1` cannot serve here: it joins the spans, so it leaves out contributed sessions without any, and it says nothing about a remembered system without sessions. Two queries replace it for the list:

- the remembered systems with the names of their nodes;
- the contributed sessions outside the trash, **left** joined to their spans.

Every pair of session and root found by the second is dropped from the lists of single nodes, with or without spans. The rows with spans go through `Runs.divide/2` per root. Contributed sessions without spans are in no run, as in the history today.

Forgetting a system deletes these records, so its sessions fall back to their nodes with no further code. A node that was kept out by a conflict never contributed and stays listed by itself.

### 3. When a recording ended is `Gaps.interval/2`

It is what the runs and the timeline use: an open span counts as going on until 45 seconds without a heartbeat, and then as ended at the last one. "Being recorded" means that the last span is open (`ended_at` is nil) and this end is now, for a session. A run is being recorded when that holds for any span in it: a node that records on can outlast one that began later. A recording starts with its first span, as the timeline does. `state == :active` is not used, as a session stays active while its node is disconnected.

A session without spans has its start (`inserted_at`) in place of an end and no length. The latest recording is the one with the latest end, for the order of the systems, for the recordings of one and for the view that decides its mark. Insertion time alone would be wrong for a session that was taken up again.

### 4. Which views are matched

**Systems of one node:** by the stored description, as descriptions differ between sessions. A row is judged by its latest session; an open row matches each session shown. The sessions are read together with only what matching uses: custom properties and the names of modules, parameters and commands. The page keeps the names of the systems with a view by session id until definitions are loaded, since a stored description does not change. The target is worked out from them each time, with the roots the session contributed to as `parts` of `SystemNav.rows/3`: which system a shared subsystem belongs to changes when a distributed system is forgotten.

**Distributed systems:** by whether a loaded definition gives a view for the reference of the root or of a subsystem, taken from what the sessions in the last run declare under that root, and not from other systems of these nodes. These declarations are in the first query already. A system without a run is not marked, whether its sessions were purged, are in the trash or have no spans.

*Alternative:* assembling the end of every run, as the history does. That takes the descriptions of all its nodes, and the roles of every session that may have replaced one, for each run on screen. It would only decide whether to mark a run, while its history has to open anyway: it explains what is missing, and an earlier time may have a view.

The list shows 50 systems and 20 recordings at first, with "Show more". When the address names a system further down, it starts long enough to include it.

**Queries and payload:**

| | Queries | Read | Sent to the browser |
|---|---|---|---|
| List | 3 | about 250 KB here: the declarations, about 80 B per session, and the spans of distributed systems | – |
| Views of the rows shown | 4 | at most one session per row; 50 rows are about 7,000 names here | about 25 KB for 50 rows |
| Opening a system of one node | 4 | at most 20 sessions | about 8 KB |
| Opening a distributed system | 0 | – | about 8 KB |

These payloads are estimates; the number of queries is tested. None of them reads the value hypertables, so the length of a recording does not matter, only its number of spans. The page keeps the start, end and node names of runs, not their spans.

### 5. A page of its own at `/browse/systems`

`SystemRecordingsLive.Index`. `DataBrowserLive.Index` is built around AshPagify, its state filter and per-session actions, none of which apply. A shared component draws the switch on both pages.

The open row is in the address: `?system=<name>&node=<equipment id or address>` for a system of one node, `?system=<root>` for a distributed one. One row is open at a time, which keeps the address short, bounds the work and gives the way back something to point to.

The list and the views are read off the page process with `start_async`. Changes while a read runs are collected into one more read afterwards.

### 6. The list is read again on events, and every 15 seconds

The page listens to the topics for node services, distributed systems and system definitions. It does not listen to the state changes of clients, unlike the Systems page: a node that keeps failing to reconnect would cause a read each time. Events are not enough: distributed systems are announced before they are stored, and spans are written later than the events that cause them, by another process. So the page also reads the list every 15 seconds while it is open, which bounds how long anything stored can be out of date, whatever wrote it. An open span whose service was killed counts as going on for 45 seconds by decision 3.

*Alternative:* announcing each stored contribution and span. It would add messages to the recording path for the sake of one page, and miss retention and the trash.

What a distributed system's nodes are doing, and whether it can be forgotten, comes from `DistributedSystems.list/0` and is current at once.

### 7. The Systems page's "off" section is removed

`DistributedSystems.list/0` keeps returning such systems, as the live address of one still explains itself. `SystemsLive.Index` drops what it puts under "off" today, those without a contributor and without a conflict (an outsider can claim a role of a system whose own nodes are all gone), and its text leads to `/browse/systems`. `SystemsLive.Forget` is mounted on the new page too; it stays on the live pages, where nodes are forgotten.

### 8. One menu component for live and historical views

`Nav.subsystem_menu` takes a function from local name to address instead of calling `view_path/2`. Its entry comes from the existing `SystemNav.node_entries/5`, given the stored node or the assembly's virtual node. It is shown when a system other than the one on screen has a view. In a live view this is the rule it has today.

The links carry the time on screen, like the links a view's body gets from `Widgets.subsystem_path/2`, and the interval. While a read is on its way, playback or the interval bar can have moved the interval past the time on screen. The interval is then left out, since the page opened would otherwise move the time into it. They are therefore sent again with each step, about 100 B per entry. Taking the time from the address would send less but open the wrong time during playback, when the address does not follow.

For a distributed system the entry is worked out where the assembly is, and only when the sessions of the chosen time change. It takes the roots a session contributed to as `parts`, as the way back does. It is kept from before when there is no assembly or it has problems; a conflict still gives an assembly, but not one to navigate by.

### 9. Whether the lanes are open is in the address

Going to another run opens the page anew on purpose, so that nothing of the run before is left (`handle_params/3`, and the tests for it). An assign would be lost there. The address gets `nodes=open` when the lanes are open, and the links to other runs, the updates while scrubbing, the redirect to another run in `handle_params/3` and the reload on new definitions keep it. During playback the button changes only the assign, as the address is not updated then: that would set the time back. Pausing brings the address up to date. Without it they are collapsed.

*Alternative:* changing runs without opening the page anew. That gives up the isolation that rule was made for.

`layout/3` leaves the lanes out; they get a callback of their own, called only when they are open, on opening them and when the interval changes. The control is a button with `aria-expanded` in the row of the play controls, not a `<details>`, whose state LiveView would reset and whose content would be sent although hidden.

The note that plots end with their recording moves out of the lanes and stays visible. The names of nodes that are off and the gaps on the timeline do not come from the lanes.

### 10. The way back

`Session.open/1` knows the node also when it finds no view, and returns where to go back to in its errors as well. The row is that of the top-level system that contains the one on screen, in the order of the Systems page (`SystemNav.rows/3`, with the parts of distributed systems last, so a shared subsystem belongs to the node's own system). If that top-level system contributed to a root of its name, it is the row of the distributed system, without `node`. Without a session there is no row.

### 11. The icon is a component

`system_icon` renders the four squares and, given a number of nodes, a small badge with a label for screen readers. It replaces the four uses of `hero-share`, and gets the number wherever the squares lead to a distributed system already: the subsystem menu and the "view" links of the dashboard's list of systems.

The number is that of the nodes that belong to the system, there or missing. For the recording of a session, `DistributedSystems.roots_of_session/1` returns it with the names, in the same query. `DistributedSystems.recordings/1` returns it for the history, with its query for the system. In a live view it is the contributors and the missing nodes together. The control for the lanes says how many nodes the run has, which can be fewer.

Two uses of the squares for other things change: the Dashboard link of the live view and the "All" tab of the list of nodes.

## Risks / Trade-offs

- **[The list reads every session's `systems` property, every 15 seconds per open page]** → 46 ms for 1,600 sessions, so about a second for 30,000. It runs off the page process, one read at a time, and retention limits the number. If a deployment outgrows it, decision 1's table can be added behind `RecordedSystems` without changing the page.
- **[Test setups fill the list]** Names that were top-level in early descriptions stay listed until their sessions are purged, such as `massflow_contr1_system` here. → They sort to the end by their last recording. A filter can follow if needed.
- **[A distributed system is not greyed out although its last run had no view]** → Its history says why. Marking it would cost the assembly of every run.
- **[Someone looks for an off system on the Systems page]** → The page's text leads to the list of recorded systems.
- **[Specs of three changes in flight]** The deltas here replace requirements added there. → Those are archived first; see tasks.md.

## Migration Plan

No database migration, no effect on existing data. Rolling back is deploying the previous version.
