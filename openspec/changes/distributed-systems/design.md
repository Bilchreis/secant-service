# Design

## Context

See proposal.md for the motivation. A prototype exists on the local branch `rfc-110-distributed-systems` of secant-service (commits `a8f25d0`, `26dd91a`, `8df5484`, on top of `932dce4`). It ran against the three SOTEX nodes with the unchanged `BatteryHotel` and `BatteryHotelSlot` views. Decisions below marked *(prototype)* are proven there; those marked *(new)* are not implemented yet.

What shapes the approach:

- Matching a system to a view (`SecantServiceWeb.Systems.view/2`), listing it (`SystemNav.rows/2`) and building its tab all take one node's description.
- `SystemsLive.Show` keys values, plots and pending writes by module name, and sends to the page's one node.
- Node services run for days. Nothing here may touch the client connections or the recording.
- RFC-110 is a draft. Its wire format is the existing `systems` property, so nodes and stored descriptions stay valid whatever becomes of it.

```
 node A ----+   describe    +-------------------+  ETS   +--------------+
 node B ----+-------------> | DistributedSystems| -----> | Systems page |
 node C ----+  (per session)|  assemble, match  |        | tabs         |
                            +-------------------+        | live view    |
                                                         +--------------+
 node A ----- values, plots, writes of A's roles ------------^  |
 node B ----- values, plots, writes of B's roles ------------^--+
```

## Goals / Non-Goals

**Goals:**

- View definitions work for a distributed system without knowing about it.
- A page for one node behaves and costs the same as before.
- A wrong or slow node cannot take other systems down.

**Non-Goals:**

- A general "virtual node" for the rest of the service. Only system views use it.
- Following RFC-110 beyond structure. Its statuses Unverified, Incomplete and Complete need schema definitions.

## Decisions

### Assemble into a virtual node *(prototype)*

`SecantService.Systems.Distributed.assemble/1` is a pure function from `[{node_id, description}]` to assemblies. Each carries a map shaped like a node description: its `systems` are the merged systems keyed by path (`hotel1.slot1`), its modules are named `host:port/module`, and a side table leads from those names back to the node and module. Matching, listing and tabs then run on it unchanged.

*Alternative:* teach the matching about several nodes. That touches every reader of `systems` and the definitions' API, for the same result.

Because paths use `.` and module names use `/`, names containing either are rejected as unusable. SECoP names contain neither.

### Merge without opt-in, but never on conflict

Merging by root name is what RFC-110 says. Two unrelated nodes that use one generic name fall into two cases:

- Both declare the same roles, the usual case for a copied configuration. This is a conflict: nothing is assembled, both keep their views, and the Systems page says why.
- Their roles complement each other. They are assembled, and only the list of contributing nodes gives it away. That list is therefore always visible in the view's header.

*Alternatives:* an allow-list in the service's configuration, or an `instance_id` in the description. The first moves knowledge out of the nodes, which RFC-110 wants to avoid. The second is an open question of the RFC and can be added in `assemble/1` as another grouping key, without changing anything else.

One conflict anywhere rejects the whole assembly, not only the subsystem it is in. A view with a silently missing slot would be worse than none, and the parts are still there per node.

### One process, results in ETS *(prototype)*

`SecantServiceWeb.DistributedSystems` holds each running node's trimmed description, assembles again on services started or stopped, connection changes and definition loads, and writes the result to ETS. Pages read ETS in `mount/3`, so tabs are in the first render. It broadcasts only when the list changed.

Reading a description is one call to `NodeValues` per started session, in a task of its own. There is no database query.

*Alternative:* extend `SystemNav.Cache`. Its unit is one node, refreshed independently, and it keeps no descriptions. Assembly needs all nodes at once. The two stay separate, and share the subscription to the client PubSub, with its retry after a runtime restart, through a small helper instead of a second copy *(new)*.

Assembly is given up past 5000 systems per root, which bounds shared subsystems that multiply.

### When a system counts as distributed *(prototype)*

From the moment two nodes contribute, until none is left. The process remembers equipment ids per root in memory, which gives the "missing" list and keeps the address stable while a node restarts.

*Alternative:* store them in the database. This would survive a restart, but needs a way to forget nodes that were retired, and so a UI. Left out until someone needs it.

### Address *(prototype)*

`/systems/distributed/<root>[.<role>…]` uses the existing route. No node can have the address `distributed`, because it has no port.

*Alternative:* a route of its own. It would lead to the same LiveView and make every link builder choose between two shapes.

### No view of a node's part *(new)*

In the prototype, a node's part of the hotel could still be opened, and the dashboard's button did just that. The page had the hotel's name but only one node's values, and its tab existed only while it was on screen. Two things with one name in the tabs, one of them coming and going, cannot be explained to a user.

So an assembled system is the only live view of its parts. `SystemsLive.Show` redirects from a part to the assembled system when the page is opened. It does not redirect a page that is already open, because that would throw away what the user typed; such a page keeps its tab until it is left.

The view of just one node is a system that node declares: a second root next to the shared one, which can contain the same subsystems. This needs nothing new in the protocol, gives the view a schema and a name of its own, and is assembled with nothing as long as its name is unique. The name has to be, as for every root: two temperature nodes that both call it `temperature_control` would be taken for one system.

*Alternatives:* keep the part's view and label it “this node's part” — it is mostly empty slots, and doubles every tab. Or let the service make up a system for every node — it would have no schema, so no definition could give it a view, and the dashboard already shows a node as a whole.

### The dashboard's button in parts *(new)*

`system_views_button/1` gets the node's own roots and the distributed systems it contributes to, from `DistributedSystems.list/0`. The own part keeps today's button or menu. Each distributed system adds a button with its root name and a different icon. The parts wrap on a narrow header. The dashboard subscribes to the distributed systems' topic; reading them is an ETS lookup.

A node alone in declaring `hotel1` looks like a node with a system of its own. It cannot be told apart, and the button changes when a second node joins.

### Per-role node in the view context *(prototype)*

The context gets `nodes` (role path to node) and `offline` (role paths whose node is not connected). Modules are keyed by name on a page of one node, as today, and by `{session uuid, name}` in a distributed system. The live view subscribes to each contributing session, and matches again only when the set of sessions changes, keeping drafts and pending writes of roles whose node stayed.

`sys.writable?` keeps its meaning for one node, and in a distributed system says whether *any* node is connected. Bodies use `writable?(sys, role)` *(new)* and `offline?(sys, role)`. The server checks every write against the role's node, so a body that asks the wrong question shows a dead button but sends nothing.

### Plot updates name their node *(prototype)*

`PlotCache` messages do not say which node they are from. A second topic per node carries the same messages wrapped with the node id. It is only used by pages of distributed systems.

Query count and payload: each plot widget loads its role's plot from its own node's session, exactly as in a view of one node. A view with *n* plots makes the same *n* loads, with the same limits on points for a long recording. No query spans nodes, and none is new.

### Subsystem addresses in the context *(new)*

The context gets the addresses of the matched system's subsystems that have a view, by role path. They are computed where the match is made, live and historical, since the description is at hand there. A function returns the address for a role or nil, and in a historical view keeps the chosen time. This replaces the database lookup in secant-systems (`HZB.Systems.SubsystemLinks`), which cannot work for a distributed system because it has no session.

### Marking a disconnected node's values *(prototype, plots new)*

Widgets carry `data-offline`, styled as a hatched background with a signal-slash icon and a tooltip prefix. Dimming alone is already used for stale values. In SVG, where neither works, text is struck through and shapes lose their fill and get a dashed outline. This applies to views of one node too. Plot widgets get the same icon and tooltip on their frame; the line itself is recorded data and stays as it is.

### States of a part *(new)*

| State | When | Look |
| --- | --- | --- |
| live | the role's node is connected | normal |
| disconnected | node lost, services running | last value, hatched, signal-slash icon |
| missing | absent, and expected or once provided by a node that left | warning icon, dashed outline, no value, full strength |
| not there | absent, optional, never provided | about a quarter of the opacity, no value, no colour |

One function in the widget kit gives the state of a role or role path; widgets and bodies both use it. `sv_part` wraps a piece of HTML or an SVG group and sets `data-part`. CSS does the rest, and hides the marks of the widgets inside, so a part of ten readings shows one mark. A definition that wants its own look asks for the state.

An optional part is indistinguishable from one that is not installed (RFC-110 says so too), which is why it is faint and not a warning. For nodes that left, `DistributedSystems` remembers the role paths each contributor provided, next to its equipment id.

*Alternative:* leave absent parts out, as bodies do now. The drawing then changes shape as nodes come and go, and nobody sees that something is missing.

### A third level, `expected` *(new)*

`required` is a promise to the author of a view: the body may rely on these roles, and a system without them does not match. A missing required part can therefore never be shown in the view. That is right for the queue of a potentiostat view and wrong for the temperature of a hotel slot, which belongs there but which the view can do without.

So `SystemView` gets `expected` next to `required` and `optional`, of the same shape. For matching and reading it is the same as `optional`; it differs only in how an absent role is shown. Matching does not change, a view without `expected` behaves as before, and historical views follow the same rules.

`SystemView.expected/1` turns the required roles of declarations into expected ones, as `optional/1` turns them into optional ones; `optional/1` also takes expected ones, so an optional part is faint as a whole when absent. `at/2` and `merge/1` treat the new level like the others. A role named at several levels gets the strictest.

*Alternatives:*

- Open views although required roles are absent. Then `required` promises nothing, and a potentiostat view opens without a potentiostat.
- Take “required” from the schema. In `BatteryHotelSlot` all five parts are required. This needs the schema definitions, which the service does not keep (deferred in issue #123), and would still not say what the view can do without.

When a view does not match, the page finds out which required roles are absent by asking the definitions for the system's name and version again. Only this page does so; matching itself still gives a match or nothing.

## Risks / Trade-offs

- [A node that declares only its part has no view of its own] → declare a second root; the dashboard shows the node in any case.
- [A view declares a part as required that it could do without, and does not open while a node is off] → the page names the role; the guide says when to use which level.
- [Unrelated hardware is assembled because of a shared generic name] → contributing nodes are always in the header; writes go only to the node of the role; the guide says that root names must be unique. This risk is accepted, not removed.
- [RFC-110 changes before it is accepted] → the merge rules are in one pure module with its own tests.
- [After a restart with a node off, a system falls back to its node's address and a bookmark does not open] → documented; the page updates by itself when the node connects.
- [A missing optional node on a cold start only shows as faint parts] → not distinguishable from one that is not installed without a list of expected nodes; out of scope.
- [A page following many nodes gets all their value batches] → each batch is filtered by an index of the parameters the view reads, as today, and causes no render when nothing matches.
- [The checker pin points to an unmerged branch] → the checker change is merged and tagged first; see tasks.

## Migration Plan

No database migration, and no effect on hypertable data. The supervision tree gets one more process, so the service has to be restarted, as with any release; a recording gap is marked as usual. Before the update, check that no two unrelated nodes share a top-level system name. Rolling back is deploying the previous version.

Start from the prototype branch. Its direct edit of `openspec/specs/system-views/spec.md` is reverted there, since this change's delta replaces it.
