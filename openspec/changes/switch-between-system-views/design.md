# Design

## Context

- `SystemsLive.Show` (`/systems/:node/:local_name`) mounts one system: it parses the address, subscribes to its node's topics plus `node_services`, `system_definitions` and the client's `state_change`, takes a snapshot with `NodeValues.get_snapshot/1`, and matches only the one entry with `SecantServiceWeb.Systems.view/2`. Other nodes' `node_services_*` and `state_change` messages already reach the page and fall through to the catch-all `handle_info`.
- On a definitions load the page `push_navigate`s to itself, so anything computed at mount is recomputed with the new definitions for free.
- `SystemsLive.Index` builds the Systems page from `NodeServices.list_node_id_services/0` + `NodeValues.get_node_db/1` per node, `SecantService.Systems.tree/1` and `SecantServiceWeb.Systems.views/1`, flattening the tree (private `flatten/2`) into rows with `ancestors` in natural order.
- The dashboard's `DashboardComponents.NodeTabs.node_tabs/1` is the visual model: `min-h-11` bordered tabs with a state dot, the name and the address on two lines, the current one with `border-primary`.
- A test (`system_view_live_test.exs`, "another node stuck in its handshake does not delay the mount") guards against another node slowing the mount. `NodeValues.get_node_db/1` is a `GenServer.call` with the default 5 s timeout, `NodeControl.client_state/2` a `:gen_statem.call` with a caller-given timeout; both can be slow for a busy or stuck node.

## Goals / Non-Goals

**Goals:**
- One pure function that turns a node description and its view matches into navigation entries, shared by the Systems page's ordering so tabs, menu and Systems page never disagree.
- The system on screen renders exactly as fast as today; other nodes are read off the mount path.
- No layout shift when switching between systems of the same node.

**Non-Goals:**
- Caching node descriptions or matches across pages (a registry of matched views). Reading a handful of nodes per mount is cheap; a cache would need its own invalidation on services and definitions changes.
- Keeping the LiveView process across switches.

## Decisions

### Switch with `navigate`, not `patch`
Tabs and menu entries are `<.link navigate={~p"/systems/#{address}/#{local_name}"}>`. A switch may change node, subscriptions, plot components, write locks and in-flight writes; a fresh mount resets all of that correctly, and the page already relies on re-mounting itself for definitions loads. Within the same `live_session` a navigate reuses the socket, so it costs one mount, not a page load.
*Alternative:* `patch` with a `handle_params` that tears down and reloads (what the dashboard does for nodes). Rejected: the dashboard needs it to keep per-page state (hidden nodes); here there is none, and resetting `locks`, `sent`, `sys.writes` and subscriptions by hand is where bugs would hide.

### A pure navigation builder, `SecantServiceWeb.SystemNav`
New module with:
- `rows(node, views)`: the Systems page's flattened rows (moved from `SystemsLive.Index.flatten/2`, same fields: `local_name`, `reference`, `description`, `parent`, `ancestors`, `subsystems`, plus `view?`). `SystemsLive.Index` calls it instead of its private copy, so its behaviour does not change.
- `node_entries(address, node, views, connected?)`: one entry per openable top-level system: `%{address, equipment_id, local_name, target, connected?, members}`, where `target` is the local name the tab opens (itself if it has a view, else the first member with a view in row order) and `members` are the rows of its tree kept when they have a view or a descendant with one, each with its `depth` and `view?`. Repeat leaves are already dropped by `rows/2`, so a shared subsystem shows under the system that first reaches it, as on the Systems page. Each entry also carries `module_count`: the distinct module names reached from the system's roles, following subsystem references to any depth with a visited set. This walks `SecantService.Systems.entries/1` rather than the tree, because the tree turns a second reference to a shared subsystem into a leaf with no modules, and that subsystem's modules still belong to both systems for counting.
- `sort(entries)`: by `module_count` descending, then node address, then local name in natural order (the tree's natural key, so `mfc_10` follows `mfc_9`). Applied to the merged entries of all nodes on every change, so a node connecting or a definitions load can move tabs.
- `current(entries, address, local_name)`: the entry whose tree contains the system on screen (for the marked tab and the menu).

All pure, tested without processes.

### Own node synchronously, other nodes with `start_async`
- When `load/1` succeeds, the page computes its own node's entries from the description it already holds (`Systems.views(node)`, `SecantService.Systems.tree(node)`) and the `@connected` it already tracks. The own tab and the subsystem menu are therefore in the first render, and switching inside one node shifts nothing.
- On a connected mount, each other node from `list_node_id_services/0` is read in its own `start_async({:nav_node, node_id}, …)`, so a slow node holds back only its own tabs: `get_node_db/1` and `client_state(node_id, 500)`, then `views/1` and the tree, all inside the task, bounded by a `Task.async_stream` timeout of 1 s (`on_timeout: :kill_task`). A node that times out or errors is skipped. `handle_async` puts the result into `@nav_others` (`%{node_id => {uuid, entries}}`, the uuid to judge `state_change`s); the own node's entries are `@nav_own`. A later read of the same node (after `node_services_ready`) replaces one still running.
- The own node's slot is always the one computed in the page, never replaced by the async result or removed by `node_services_stopped`, so "the system on screen keeps its tab" holds.
*Alternative:* read all nodes synchronously in mount with a short deadline. Rejected: even a 200 ms bound would be a visible delay on every switch when one node is busy, and the existing stuck-node test spells out that this must not happen.

### Following the nodes
- `{:node_services_ready, other, _uuid}`: `start_async({:nav_node, other}, …)` re-reads that node the same way (one node, same timeouts). Its own node keeps the existing reload path, which now also recomputes the own entries.
- `{:node_services_stopped, other}`: drop `other`'s entries.
- `{:state_change, topic, state}` for another node: update that node's entries' `connected?` (map from address to node id kept alongside). For the own node the existing clause already updates `@connected`; the own entries follow it.
- `{:system_definitions, _}`: unchanged; the re-mount rebuilds everything.

### Components
New `SecantServiceWeb.SystemViewComponents.SystemNav` (beside `DashboardComponents.NodeTabs`):
- `system_tabs/1`: `<nav id="system-tabs" aria-label="Systems">` with `flex flex-wrap gap-2`, one link per entry, styled like the node tabs (state dot, local name, `equipment_id · address` in `font-mono text-[11px] text-muted`), `aria-current="page"` and `border-primary` on the current one. Rendered above the sticky header, not inside it, as on the dashboard. Rendered whenever there is at least one entry, as the dashboard shows a single node tab.
- `subsystem_menu/1`: a daisyUI `dropdown` in the sticky header right after the system reference, its button showing the system on screen and a chevron; the content a `menu` (`max-h-[60vh] overflow-y-auto`) of links indented by depth, labels for members without a view, the current one with `menu-active`/`aria-current`. Rendered only when the current entry has at least two members with a view.
- DOM ids from the hex-encoded `address/local_name` key, as the Systems page does: `#system-tab-<hex>`, `#subsystem-<hex>`, plus `#system-tabs` and `#subsystem-menu`.

The unavailable states (`:starting`, `:unknown_node`, `:no_view`) render the tabs too when other nodes' entries are loaded, so a dead link can still switch elsewhere; they have no menu.

## Risks / Trade-offs

- [Matching all entries of the own node at mount instead of only the one on screen] → `Systems.views/1` is pure and linear in entries × definitions; a node like `gas_dosing` has ~15 entries. Measured once in the tests' fixture; if it ever shows up in a profile, it can move into the async task with the own tab rendered from `@match` alone.
- [Per mount, one `GenServer.call` and one `gen_statem` call per other node] → parallel, bounded at 1 s / 0.5 s, off the render path. No database queries and no recording or plot payload changes; the tab data is a few hundred bytes per node.
- [A slow node missing from the tabs until its next `node_services_ready`] → accepted by the spec; the Systems page still lists it.
- [A node too busy to answer `client_state` within 500 ms is shown disconnected until its next `state_change`, which may not come while it stays connected] → accepted: rare, the dot is informational, and leaving the node out instead would hide its tab just as long.
- [Navigating away with a write in flight] → same as following the existing "← Systems" link today: the task's ownership check fails or its reply is dropped with the old process. No change.
- [Tabs move when a larger system's node connects or a node's description changes, so a tab is not always where the user last saw it] → accepted: the order puts the biggest setups first, which is the point. The tabs only move on node or definition events, never on value updates, and the current tab stays marked wherever it lands.
- [Module count as a proxy for importance] → it is cheap, needs no configuration and is stable for a given description. A configurable order or pinning would be a later change.
- [Many top-level systems wrap the tab row onto several lines] → acceptable at lab scale; hiding tabs is out of scope.

## Migration Plan

No migrations, no change to hypertables or stored data, nothing to the node connections. Deploying is a code change to two LiveViews; rollback is reverting it. Adding or removing modules of the web layer only: no supervised processes are renamed, so a hot reload in dev is safe.
