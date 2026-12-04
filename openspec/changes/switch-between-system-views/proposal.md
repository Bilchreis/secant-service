# Proposal

## Why

A system's live view (`/systems/<host:port>/<local_name>`) has only a link back to the Systems page. Going from `gas_dosing` to another setup's system, or into one of `gas_dosing`'s subsystems, takes a detour through the Systems page every time. The dashboard already solves this for nodes with a row of node tabs above the node; the live view should offer the same for systems.

## What Changes

- The live view gets a row of **system tabs** above its header, one tab per top-level system (a system that is no other's subsystem) of every node with running services that can be opened in a view. The tabs are ordered by how many modules each system binds (subsystems included), largest first, across all nodes. Each tab shows the system's local name, its node, and the node's connection state; the tab of the system on screen (or of the top-level system containing it) is marked. Clicking a tab opens that system's live view.
- The live view's header gets a **subsystem menu** when the top-level system on screen has subsystems with views: a dropdown listing them in tree order, indented by depth, that opens the one chosen. On a subsystem's page the menu shows that subsystem as current and also offers the top-level system itself, so the user can go back up.
- A top-level system without a view of its own but with subsystems that have one still gets a tab; the tab opens its first subsystem with a view, and its subsystem menu lists the rest.
- The tabs and the menu follow the nodes without a reload: a node's systems appear when its services start, disappear when they stop, and are matched again when its description changes or the system definitions load.
- Reading the other nodes for the tabs never delays the view itself: it happens after the page is connected, and a node that does not answer in time is left out until its services next report ready.

Out of scope:

- The historical view (`/browse/node/<uuid>/systems/<local_name>`) gets no tabs or menu and stays reachable as today: from the live view's History link, or the data browser → node → its systems. Easier exploration of recorded systems is tracked separately in #214.
- Hiding tabs (the dashboard's per-node hide/show), and reordering or pinning them by hand.
- Systems without any view in their tree: they stay reachable only from the Systems page, which is unchanged.
- Any change to matching, system definitions, the Systems page, or the dashboard's node tabs.

## Capabilities

### New Capabilities
- `system-view-navigation`: moving between the live views of systems from inside a live view: the top-level system tabs, the subsystem menu, and how both follow nodes and definition loads.

### Modified Capabilities

None. The live view's existing requirements in `system-views` keep their behaviour; this change only adds navigation around the view body.

## Impact

- `lib/secant_service_web/live/systems_live/show.ex`: loads the switcher entries after connect, handles other nodes' `node_services_ready` / `node_services_stopped` and `state_change` messages, renders the tabs and the menu.
- New function components for the tabs and the menu (next to the dashboard's `NodeTabs`), and a small pure module that turns node descriptions and their view matches into switcher entries, shared in spirit with the Systems page's tree flattening.
- Tests in `test/secant_service_web/live/system_view_live_test.exs` (or a new file beside it) for the tabs, the menu and their updates.
- No database, migration, recording or node-connection changes. No new dependencies.
