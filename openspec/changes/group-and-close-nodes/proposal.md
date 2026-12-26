# Proposal

## Why

Every node the service has ever connected to stays in the dashboard's node list until the service restarts. Test runs start the same few nodes on a new port each time, so the list fills up with dead ones: one dashboard showed 96 nodes, one of them online, with only 12 different equipment ids. The live nodes are hard to find, the system views' tabs fill up the same way, and nothing in the UI can remove a node.

## What Changes

- **Nodes are grouped by equipment id on the dashboard.** Each equipment id gets one button and, when several nodes share it, a dropdown to choose one.
  - The online nodes come first in the dropdown, then the disconnected ones, the last to disconnect first, each with the time it disconnected.
  - The button opens an online node when there is one, otherwise the one that disconnected last.
  - A node coming online never switches the page by itself.
- **The dashboard opens on an online node** when there is one, instead of an arbitrary one.
- **Hiding applies to an equipment id,** so a new node of a hidden group stays hidden.
- **Systems are grouped the same way.** The live view's tabs show one tab per equipment id and system name. The Systems page shows one section per equipment id, with a choice of node.
- **Disconnected nodes can be closed** from the dashboard: one node, the disconnected nodes of a group, or all of them. Each asks for confirmation first.
  - Closing stops the reconnect attempts, ends the recording and removes the node for every viewer.
  - The recording stays in the data browser. It is no longer active, so the normal retention period starts.
  - A node that has reconnected in the meantime is not closed.
- **Connecting by hand has no node limit any more.** The limit of 50 counted disconnected nodes and never applied to discovered ones, so stale nodes blocked "Connect node". The undocumented `max_connected_nodes` setting is removed.
- **`secant_client` is updated to 0.5.4,** which reports when a node disconnected.

### Out of scope

- **Closing nodes automatically,** for example after some time disconnected.
- **Closing a connected node,** and closing from the Systems page or a system view.
- **Access control.** Everyone who can open the dashboard can connect and close nodes, as they can connect and pause them today.
- **Retention.** Its periods and the favourites rule stay as they are.
- **Grouping recordings** in the data browser.
- **Remembering hidden groups or the chosen node** across page loads.
- **A database migration.**

## Capabilities

### New Capabilities

- `dashboard-node-navigation`: how the dashboard lists nodes: grouping by equipment id, which node a group opens, the order and labels in its dropdown, hiding groups, and the node the dashboard opens on.
- `node-connections`: connecting nodes by hand and closing disconnected ones: which nodes can be closed, the confirmation, what happens to the recording, and how open pages follow.

### Modified Capabilities

- `system-view-navigation`: the tabs are grouped by equipment id and system name, with a dropdown for the node. This changes what a tab shows, its order, which one is current, and what choosing it opens.
- `system-views`: the Systems page groups nodes by equipment id and shows the systems of one of them at a time.

## Impact

- **Dependency:** `secant_client` 0.5.3 → 0.5.4 (`mix.lock`; `~> 0.5.0` already allows it).
- **Node lifecycle:** `SecantService.NodeManager` gains closing. It stays the only place that ends a session.
- **Dashboard:** `DashboardLive.Index`, `NodeTabs`, `NodeHeader.stale_banner/1` and `SecantService.Model`.
- **System views:** `SystemNav`, `SystemNav.Cache`, the `SystemNav` components, `SystemsLive.Show` and `SystemsLive.Index`.
- **PubSub:** a new `{:node_closed, node_id}` message on the node services topic.
- **Configuration:** `max_connected_nodes` is no longer read.
- **Database:** no migration. Closing uses the existing archive transition.
