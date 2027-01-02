# Design

## Context

See proposal.md for the motivation. The change `distributed-systems` is the base:

- `SecantServiceWeb.DistributedSystems` is one process. It holds the descriptions of running nodes, assembles them with the pure `Distributed.assemble/2`, and writes the result to ETS, which the pages read.
- Its `seen` map, `%{root => %{node name => role paths}}`, is all that is remembered. It drops a root with fewer than two nodes. A node's name is its equipment id, or its address without one.
- A distributed system is listed when two nodes contribute, or `seen` knows it, or its name has a near-twin that differs in case.
- `"distributed"` stands in for a node's address in routes, tab keys and the page's node. Links are put together from it in five modules.
- A session is a row in `sec_nodes`, kept with its full description until it is trashed and purged.

The process starts after the Repo, but it must work without the database. Node services and recording already go on through an outage.

## Goals / Non-Goals

**Goals:**

- Pages keep reading ETS only. Opening one costs no new query.
- One place decides what is remembered, in memory. The database is a copy of it.
- The next change can find the sessions of a system without reading descriptions.

**Non-Goals:**

- A generic model of systems in the database. Systems of one node stay in the node's description.
- Several service instances that share a database.

## Decisions

### The root name is the identity

RFC-110 connects nodes by root name and nothing else, so the record has a unique `root`, compared exactly. It also has a UUID as primary key, so that a later `instance_id` in the RFC can become part of the identity without touching the other two tables.

### Three tables

| Table | One row per | Columns besides the key |
| --- | --- | --- |
| `distributed_systems` | root name | `root` (unique), `system`, `version`, `description`, `inserted_at` |
| `distributed_system_nodes` | node that belongs to a system | `distributed_system_id`, `name`, `address`, `roles` (paths); unique on system and name |
| `distributed_system_sessions` | session that contributed | `distributed_system_id`, `sec_node_id`, `contributed_at`; unique on both ids |

The nodes table says what belongs to the system *now*. It replaces `seen` across restarts, and forgetting a node deletes its row. The sessions table says what contributed *ever*, is only added to, and is what history needs. The roles of a session are not stored: its description has them, and assembling it again gives them.

When a missing node was last there is not stored either: the recording spans of its sessions have it, are read with the records at the start, and are only wrong by the time a node ran unrecorded. A node that leaves while the service runs has the time it left. Without either, no time is shown.

Deleting a system deletes the rows of both. Purging a session deletes only its session rows, so a node still belongs to the system after its old sessions are gone. An index on `sec_node_id` keeps that purge cheap.

*Alternatives:* one table with a row per session and a “still belongs” flag. A purged session would then take the knowledge about the node with it. Or no sessions table, and history searches the stored descriptions: that reads a description of up to several hundred kilobytes per session for every page.

### A domain of its own

`SecantService.DistributedSystems` is a new Ash domain with the three resources, next to `SecNodes`. The process in the web layer calls its functions: load all, store what a system looks like now, forget a node, forget a system.

### Distributed is what has a record

A record is made when a valid assembly has two contributing nodes, as `seen` does today. From then on the system is distributed until it is forgotten, whatever number of its nodes is there. The rule “fewer than two known nodes means not distributed” goes away. This is what makes the address stable.

It has a price: when a node drops its part from its description, the other node's system stays distributed with one node, and has to be forgotten to become that node's own again. The page offers exactly that.

An invalid assembly makes no record and changes none, so a conflict that lasts a minute does not erase what is known.

### Memory first, database behind it

The process keeps `seen` as the truth and copies changes to the database:

- **Start:** it loads all records in a task and assembles running nodes meanwhile, as today. When the records arrive, they are merged: for a node known in both, memory wins, because it is newer. If loading fails, it is tried again every few seconds.
- **Change:** after assembling, each system whose remembered part or set of sessions changed is stored in a task, one task at a time for all of them, always with the newest state. On failure the same is tried again later. A system that did not change is not written, so value updates and reconnects cause no writes.
- **Forget:** the only operation that waits for the database, and only in the user's page. The process deletes the record first, then its memory, and assembles again. If the database fails, nothing is forgotten and the page says so. It waits for a store under way, so that one cannot bring the record back.

Before the first load has succeeded, nothing can be forgotten, and nothing is deleted.

A change of nodes writes at most one system row, its node rows and one session row per new session. For the hotel that is about seven rows when all nodes start. No page and no plot gets a new query.

*Alternative:* write in the process itself. A database that hangs would then stop assembling for all pages.

### Forgetting

Offered for a node that is disconnected or missing, and for a system of which at most one node is connected. With two there, it would be recorded again at once. The dialog says that recordings are kept and that the node or system comes back by itself when it is there again.

The client keeps trying to reach a node that was switched off, and its services keep running, so without a restart such a node stays disconnected and never becomes missing. Forgetting must therefore work for it too: a node that does not belong to a system counts for it only while it is connected. Its part is then a system of that node, as for any node outside.

The server checks both conditions again, since a node can return while the dialog is open. Both controls are on the system's page and on the Systems page, in the list of its nodes.

### A conflict locks, the memory decides who belongs

A root name that is not unique shows up in three ways: a role provided twice, a different type or version, or parts that happen to fit. The last cannot be seen the first time. Once the system is remembered, it can, because the role belongs to a node that is known.

So after assembling all running nodes, two checks decide: does the assembly have problems, and does a node that does not belong provide a role of one that is disconnected or missing? If either holds, the system is in conflict, and only the nodes that belong are assembled. Newcomers wait outside, all of them, even one that would fit: which of them is right is not for the service to decide. If the belonging nodes contradict each other, or nothing is remembered yet, there is no assembled view, only the reasons.

A node that does not belong counts only while it is connected. Switching it off is what the warning asks for, and the client would keep its services, and so the conflict, for as long as it tries to reach it.

The lock covers the whole system and every node's part of it, not just the disputed role. An operator who sees a value of the wrong rig cannot be expected to know which of the other controls are still right. The list entry in ETS carries `conflict`, with the reasons and who belongs. The page reads it there before queueing a write and again when the write task asks whether it may send, so the browser is not trusted. `stop` passes, as it does everywhere else: it goes to the session on screen, and stopping is the safe outcome.

The dashboard is not locked. It operates modules of one node, which is not in doubt, and is the way out when a conflict lasts.

The controls look disabled as for a disconnected node, with their own tooltip. The warning is part of the header that stays in view.

*Alternatives:* lock only the disputed role, as first proposed: less disruptive, but it leaves the operator to judge the rest. Or take the system apart as before: safe, but switching on a copy of a rig then ends the view of the working one.

Names that differ only in case are not a conflict. They are two names, and are reported as before. A remembered system stays assembled then: a misspelt name on a new node must not take a working view away.

Controls that a view builds itself from `sys.writable?` do not look locked, but what they send is refused. `Widgets.writable?/2` and `runnable?/3` know of the lock.

### An address of its own

`live "/distributed/:path", SystemsLive.Show, :distributed`. The page stays the same LiveView with a live action instead of a special node address: following values, sending writes and drawing are the same for both kinds, and were just reviewed as one. A `path` cannot contain `/`, as such names are rejected when assembling.

One function, `SystemNav.view_path/2`, gives the address of the live view of any system, from its key. The pages stop putting links together themselves. The key prefix inside tabs stays `distributed`; it is no longer visible.

`/systems/distributed/…` gets no redirect, because it was never released.

*Alternative:* a separate LiveView. It would have to share about a thousand lines about values and writes with `SystemsLive.Show`. Splitting that module can be done later, and is easier once history shows what both need.

### Remembered systems without a running node

`list/0` returns them too, with no contributors, no rows and no tab, so that the tabs do not fill with setups that are off. The Systems page shows them in a group of their own after the running ones. Their page names the missing nodes with the time each last contributed, and opens the view when enough of them return.

### What the historical view can build on

For a system and a time, the sessions table with the recording spans gives the sessions that were being recorded. Their stored descriptions go through the same `assemble/2`, and each role has the uuid of its session, by which plots already load. Nothing in this change decides how the page picks the time.

## Risks / Trade-offs

- [Two unrelated nodes shared a root name once, and the service remembers it] → the system can be forgotten; before, a restart did that.
- [Switching on a wrongly named node locks a system that is being operated] → intended; `stop` and the dashboards still work, values stay visible, and the warning says what to do.
- [Replacing a node takes a step more than before: forgetting the old one] → the warning offers it on the spot.
- [Two unrelated complete systems with one name were usable side by side, and are now locked] → intended, since root names have to be unique; the reasons name both nodes.
- [A test setup leaves records behind in a production database] → they are listed in a group of their own and can be forgotten.
- [Someone forgets a node that is only off for maintenance] → it is remembered again as soon as it contributes; nothing recorded is lost.
- [The service is killed before a change is stored] → running nodes are read again at the start and stored then. Only a node that joined and left within an outage is lost.
- [Loading ends after pages were opened] → they get the usual broadcast and update without a reload.
- [Tests share one database and one global process] → node tests already restart the process within their sandbox; it must not be in the middle of a store when the sandbox ends.

## Migration Plan

One migration adds the three tables. It reads and changes no existing data, and takes a lock only on `sec_nodes` for the moment of adding the foreign key. The hypertables are not involved.

The tables fill by themselves as nodes contribute. Rolling back is deploying the previous version; the tables can stay or be dropped by the migration's `down`.

The change `distributed-systems` has to be archived before this one, because this one modifies its spec. Building does not wait for that.
